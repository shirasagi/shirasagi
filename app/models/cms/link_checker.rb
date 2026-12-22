#frozen_string_literal: true

class Cms::LinkChecker
  include ActiveModel::Model

  DEFAULT_HEAD_REQUEST_TIMEOUT = 5
  TEXT_HTML_MIME_TYPE = "text/html"
  UNAUTHORIZED_STATUSES = Set.new([401, 403]).freeze
  SUCCESS_STATUSES = (200..299)
  REDIRECTION_STATUSES = (300..399)
  INVALID_URI_ERRORS = [URI::Error, Addressable::URI::InvalidURIError].freeze
  # get_with_routing で利用する使い捨てのセッションストア。
  # 毎回空のセッションを返し、書き込まれた内容はどこにも保存されない。
  ROUTING_SESSION_STORE = ActionDispatch::Session::CacheStore.new(nil, cache: ActiveSupport::Cache::NullStore.new)

  cattr_accessor :ssrf_resolver, instance_accessor: false

  attr_accessor :cur_site, :cur_user, :root_url, :fetch_content
  # attr_writer :fs_url, :head_request_timeout, :max_redirection, :http_basic_authentication
  attr_writer :fs_url, :head_request_timeout, :max_redirection

  Redirection = Data.define(:count, :visited) do
    def initialize(count: 0, visited: Set.new)
      super
    end

    def increment
      with(count: count + 1)
    end
  end

  Result = Data.define(:result, :error_code, :redirection_count, :content_type, :content) do
    def self.success(redirection_count:, content_type:, content:)
      new(
        result: :success, error_code: nil, redirection_count: redirection_count,
        content_type: content_type, content: content)
    end

    def self.error(error_code:, redirection_count:)
      new(result: :error, error_code: error_code, redirection_count: redirection_count, content_type: nil, content: nil)
    end

    def success?
      result == :success
    end

    def error?
      !success?
    end

    def message
      if error_code
        I18n.t(error_code, scope: "errors.messages")
      end
    end

    def content_mime_type
      if content_type
        Mime::Type.lookup(content_type.downcase)
      end
    rescue Mime::Type::InvalidMimeType
      # 外部サイトが不正な Content-Type（例: "x-httpd-php"）を返すことがある。
      # その場合は MIME 不明として扱う（リンク抽出はしない）。
      nil
    end
  end

  def check_url(full_url, redirection: nil)
    full_url = to_addressable(full_url)
    redirection ||= Redirection.new

    if ignore_urls.match?(full_url)
      return Result.error(
        error_code: :link_check_failed_ignored, redirection_count: redirection.count)
    end

    site = find_site(full_url)
    if site.blank?
      return get_with_http(full_url, redirection: redirection)
    end

    Rails.logger.tagged(site.host) do
      generated_file_path = get_generated_file_path(site, full_url)
      if generated_file_path
        content_type = SS::MimeType.find(File.extname(generated_file_path))
        content = content_type.include?(TEXT_HTML_MIME_TYPE) ? File.read(generated_file_path) : nil
        return Result.success(
          redirection_count: redirection.count, content_type: content_type, content: content)
      end

      # retrieve internal page
      if fs_path?(full_url)
        full_url = append_access_token_if_possible(full_url)
      end

      get_with_routing(site, full_url, redirection: redirection)
    end
  end

  private

  def fs_url
    return @fs_url if instance_variable_defined?(:@fs_url)

    if root_url
      @fs_url = ::File.join(root_url, "/fs/")
    else
      @fs_url = nil
    end
  end

  def head_request_timeout
    return @head_request_timeout if instance_variable_defined?(:@head_request_timeout)

    @head_request_timeout = SS.config.cms.check_links["head_request_timeout"]
    @head_request_timeout ||= DEFAULT_HEAD_REQUEST_TIMEOUT
  end

  def max_redirection
    return @max_redirection if instance_variable_defined?(:@max_redirection)
    @max_redirection = SS.config.cms.check_links["max_redirection"].to_i
  end

  def ssrf_allow_list
    return @ssrf_allow_list if instance_variable_defined?(:@ssrf_allow_list)
    @ssrf_allow_list = Array(SS.config.cms.check_links["ssrf_allow_list"]).flatten.select(&:present?).uniq
  end

  def ssrf_deny_list
    return @ssrf_deny_list if instance_variable_defined?(:@ssrf_deny_list)
    @ssrf_deny_list = Array(SS.config.cms.check_links["ssrf_deny_list"]).flatten.select(&:present?).uniq
  end

  def ignore_urls
    @ignore_urls ||= Cms::CheckLinks::IgnoreUrlMatcher.new(cur_site: cur_site)
  end

  def to_addressable(full_url)
    full_url = full_url.to_str
    full_url = Addressable::URI.parse(full_url) unless full_url.is_a?(Addressable::URI)
    full_url.normalize
  end

  def find_site(addressable_full_url)
    @internal_domain_set ||= begin
      domains = Cms::Site.without_deleted.pluck(:domains)
      domains.flatten!
      domains.select!(&:present?)
      Set.new(domains)
    end

    return unless @internal_domain_set.include?(addressable_full_url.authority)
    Cms::Site.without_deleted.find_by_domain(addressable_full_url.authority, addressable_full_url.path)
  end

  def get_with_http(addressable_full_url, redirection:)
    http_client = create_http_client(addressable_full_url)
    begin
      resp = http_client.head(addressable_full_url.request_uri)
    ensure
      redirection.visited.add(addressable_full_url.to_s)
    end
    if resp.success?
      content_type = resp.headers['Content-Type']
      return Result.success(redirection_count: redirection.count, content_type: content_type, content: nil)
    end

    redirect_to = resp.headers['Location'] if REDIRECTION_STATUSES.cover?(resp.status)
    if redirect_to.present?
      if redirection.count >= max_redirection
        return Result.error(error_code: :link_check_failed_redirection, redirection_count: redirection.count + 1)
      else
        redirect_to = addressable_full_url.join(redirect_to).to_s
        if redirection.visited.include?(redirect_to)
          return Result.error(error_code: :link_check_failed_cyclic_redirection, redirection_count: redirection.count + 1)
        end

        return check_url(redirect_to, redirection: redirection.increment)
      end
    end

    if UNAUTHORIZED_STATUSES.include?(resp.status)
      error_code = :link_check_failed_unauthorized
    else
      error_code = :link_check_failed_not_found
    end
    Result.error(error_code: error_code, redirection_count: redirection.count)
  rescue *INVALID_URI_ERRORS
    return Result.error(error_code: :link_check_failed_invalid_link, redirection_count: redirection.count)
  rescue Faraday::SsrfFilter::SSRFError
    return Result.error(error_code: :link_check_failed_ssrf, redirection_count: redirection.count)
  rescue OpenSSL::SSL::SSLError, Faraday::SSLError
    return Result.error(
      error_code: :link_check_failed_certificate_verify_failed, redirection_count: redirection.count)
  rescue Timeout::Error, Faraday::TimeoutError
    return Result.error(error_code: :link_check_failed_timeout, redirection_count: redirection.count)
  rescue => e
    Rails.logger.error { "#{e.class} (#{e.message}):\n  #{e.backtrace.join("\n  ")}" }
    Result.error(error_code: :link_check_failed_not_found, redirection_count: redirection.count)
  end

  def create_http_client(addressable_full_url)
    proxy_options = SS::ProxySetting.instance.faraday_proxy_options
    ssl_options = SS::ProxySetting.instance.faraday_ssl_options
    faraday_options = { url: addressable_full_url.origin, request: { timeout: head_request_timeout } }
    faraday_options[:proxy] = proxy_options if proxy_options.present?
    faraday_options[:ssl] = ssl_options if ssl_options.present?
    ssrf_filter_options = {}
    ssrf_filter_options[:allowlist] = ssrf_allow_list if ssrf_allow_list.present?
    ssrf_filter_options[:denylist] = ssrf_deny_list if ssrf_deny_list.present?
    ssrf_filter_options[:resolver] = self.class.ssrf_resolver if self.class.ssrf_resolver.present?
    http_client = Faraday.new(faraday_options) do |builder|
      builder.request :url_encoded
      builder.request :ssrf_filter, **ssrf_filter_options
      # Basic 認証設定は自サイトに向けてのもの。
      # 自サイトは Rails routing で解決するようにしたので HTTP アクセスは発生しないので不要となった
      # if http_basic_authentication.present?
      #   builder.request :authorization, :basic, *http_basic_authentication
      # end
      builder.response :logger, Rails.logger
      builder.adapter Faraday.default_adapter
    end
    http_client.headers[:user_agent] += " (SHIRASAGI/#{SS.version}; PID/#{Process.pid})"
    http_client.headers[:accept_encoding] = "gzip"
    http_client
  end

  def get_generated_file_path(site, addressable_full_url)
    path = "#{site.root_path}#{addressable_full_url.path}"
    path = File.join(path, "index.html") if Fs.directory?(path)
    return path if Fs.file?(path)

    path = Addressable::URI.unencode(path).to_s
    return path if Fs.file?(path)

    nil
  end

  def fs_path?(addressable_full_url)
    fs_url && addressable_full_url.to_s.start_with?(fs_url)
  end

  def append_access_token_if_possible(addressable_full_url)
    return addressable_full_url unless cur_user

    token = SS::AccessToken.new(cur_user: cur_user)
    token.create_token
    return addressable_full_url unless token.save

    query_values = addressable_full_url.query_values
    query_values ||= {}
    query_values["access_token"] = token.token

    addressable_full_url.query_values = query_values
    addressable_full_url
  end

  # Rails.application.call は利用しない。ActionDispatch::Executor が呼び出し元（ジョブなど）の Executor を
  # reset（complete!）してしまい、ExecutionContext / CurrentAttributes が壊れるため。
  # Rails.application.routes.call を利用するので、次の点に注意する。
  # - セッションミドルウェアを通らないので、build_env で使い捨てのセッションを設定する（OmniAuth::NoSessionError 対策）。
  # - Tempfile が自動で閉じられないので try_close_all で手動で閉じる。
  # - SS::Current のコンテキストがリセットされないので SS::Current.with_scope で保護する。
  def get_with_routing(site, addressable_full_url, redirection:)
    contents_env = build_env(site, addressable_full_url)
    contents_status, contents_headers, contents_body = SS::Current.with_scope do
      Rails.application.routes.call(contents_env)
    end
    redirection.visited.add(addressable_full_url.to_s)
    unless SUCCESS_STATUSES.cover?(contents_status)
      redirect_to = contents_headers['location'] if REDIRECTION_STATUSES.cover?(contents_status) # Rack::Headers なので小文字でアクセス
      if redirect_to.present?
        if redirection.count >= max_redirection
          return Result.error(error_code: :link_check_failed_redirection, redirection_count: redirection.count + 1)
        else
          redirect_to = addressable_full_url.join(redirect_to).to_s
          if redirection.visited.include?(redirect_to)
            return Result.error(error_code: :link_check_failed_cyclic_redirection, redirection_count: redirection.count + 1)
          end

          return check_url(redirect_to, redirection: redirection.increment)
        end
      end

      if UNAUTHORIZED_STATUSES.include?(contents_status)
        return Result.error(error_code: :link_check_failed_unauthorized, redirection_count: redirection.count)
      else
        return Result.error(error_code: :link_check_failed_not_found, redirection_count: redirection.count)
      end
    end

    content_type = contents_headers["content-type"] # Rack::Headers なので小文字でアクセス
    content = nil
    if fetch_content && redirection.count == 0 && content_type.present? && content_type.include?(TEXT_HTML_MIME_TYPE)
      content = +""
      contents_body.each { content += _1 }
    end
    Result.success(
      redirection_count: redirection.count, content_type: content_type, content: content)
  rescue *INVALID_URI_ERRORS
    Result.error(error_code: :link_check_failed_invalid_link, redirection_count: redirection.count)
  rescue SS::ForbiddenError
    Result.error(error_code: :link_check_failed_unauthorized, redirection_count: redirection.count)
  rescue SS::NotFoundError
    Result.error(error_code: :link_check_failed_not_found, redirection_count: redirection.count)
  rescue => e
    Rails.logger.error { "#{e.class} (#{e.message}):\n  #{e.backtrace.join("\n  ")}" }
    Result.error(error_code: :link_check_failed_not_found, redirection_count: redirection.count)
  ensure
    try_close_all(contents_env, contents_body)
  end

  def build_env(site, addressable_full_url)
    scheme = addressable_full_url.scheme.presence || "http"
    host = addressable_full_url.host
    port = addressable_full_url.inferred_port || (scheme == "https" ? 443 : 80)

    contents_env = {}
    contents_env["REQUEST_URI"] = addressable_full_url.to_s
    contents_env[::Rack::PATH_INFO] = addressable_full_url.path
    contents_env[::Rack::REQUEST_METHOD] = ::Rack::GET
    contents_env[::Rack::REQUEST_PATH] = addressable_full_url.path
    contents_env[::Rack::QUERY_STRING] = addressable_full_url.query || ""
    contents_env[::Rack::SCRIPT_NAME] = ""
    contents_env[::Rack::SERVER_NAME] = host
    contents_env[::Rack::SERVER_PORT] = port.to_s
    contents_env[::Rack::SERVER_PROTOCOL] = "HTTP/1.1"
    contents_env[::Rack::HTTP_HOST] = addressable_full_url.authority
    contents_env[::Rack::RACK_URL_SCHEME] = scheme
    contents_env[::Rack::HTTPS] = "on" if scheme == "https"
    contents_env[::Rack::RACK_ERRORS] = $stderr
    contents_env[::Rack::Request::HTTP_X_FORWARDED_HOST] = site.domain
    contents_env["ss.site"] = site

    request = ActionDispatch::Request.new(contents_env)
    ActionDispatch::Request::Session.create(ROUTING_SESSION_STORE, request, ROUTING_SESSION_STORE.default_options)

    contents_env
  end

  def try_close_all(env, body)
    if body && body.respond_to?(:close)
      if body.method(:close).arity == 0
        body.close rescue nil
      else
        # Tempfile support
        body.close(true) rescue nil
      end
    end

    # Rails.application.routes.call を利用すると Tempfile が自動で閉じられないので手動で閉じるようにする。
    # see: Rack::TempfileReaper at https://github.com/rack/rack/blob/v3.2.5/lib/rack/tempfile_reaper.rb
    if env
      env[Rack::RACK_TEMPFILES]&.each(&:close!) rescue nil
    end
  end
end
