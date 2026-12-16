#frozen_string_literal: true

require 'docker'
require 'net/http'

# SAML のテストで IdP として Keycloak を docker で起動する。
#
# `keycloak: true` を付けた example の実行前に Keycloak コンテナを 1 つ起動し（スイートで共有）、
# スイート終了時に削除する。各 example では、`create_keycloak_realm` で専用の realm を作る。
#
# 環境変数:
#   KEYCLOAK_TEST=enable  ... CI 以外でテストを有効にする（CI では常に有効で、docker が使えない場合はテストを失敗させる）
#   KEYCLOAK_IMAGE        ... 使用するイメージ（既定: quay.io/keycloak/keycloak:26.4）
module SS::KeycloakSupport
  DEFAULT_IMAGE = "quay.io/keycloak/keycloak:26.4"
  ADMIN_USERNAME = "admin"
  ADMIN_PASSWORD = "admin"
  USER_PASSWORD = "keycloak-pass"

  module_function

  def keycloak_test_enabled?
    ENV["KEYCLOAK_TEST"] == "enable" || ci?
  end

  def image_id
    ENV["KEYCLOAK_IMAGE"].presence || DEFAULT_IMAGE
  end

  mattr_accessor :docker_container, :docker_port

  def init
    unless keycloak_test_enabled?
      RSpec.configuration.filter_run_excluding(keycloak: true)
      return
    end

    version = Docker.version["Version"]
    puts "found docker #{version} and image '#{image_id}'"

    RSpec.configuration.before(:example, keycloak: true) do
      SS::KeycloakSupport.start_keycloak_service
    end
    RSpec.configuration.after(:example, keycloak: true) do
      SS::KeycloakSupport.delete_created_realms
    end
    RSpec.configuration.after(:suite) do
      SS::KeycloakSupport.stop_keycloak_service
    end
    RSpec.configuration.include(SS::KeycloakSupport::Helpers, keycloak: true)
  rescue => e
    message = "[Keycloak Spec] docker seems not to be installed or be running: #{e.class}: #{e.message}"
    if ci?
      # CI では Keycloak のテスト（SAML のセキュリティに関する回帰テストを含む）を黙ってスキップせず、失敗させる。
      # スイート全体は止めず、keycloak: true の example だけを原因付きで失敗させる。
      warn message
      RSpec.configuration.before(:example, keycloak: true) { raise message }
    else
      warn "#{message}; examples tagged with 'keycloak: true' are skipped"
      RSpec.configuration.filter_run_excluding(keycloak: true)
    end
  end

  def base_url
    "http://localhost:#{docker_port}"
  end

  def start_keycloak_service
    # already started
    return if docker_container.present?

    Docker::Image.create('fromImage' => image_id) unless Docker::Image.exist?(image_id)

    port = rand(22_000..22_999)
    container = Docker::Container.create(
      'Image' => image_id,
      'Cmd' => %w(start-dev),
      'ExposedPorts' => { '8080/tcp' => {} },
      'Env' => %W(
        KC_BOOTSTRAP_ADMIN_USERNAME=#{ADMIN_USERNAME} KC_BOOTSTRAP_ADMIN_PASSWORD=#{ADMIN_PASSWORD}
        KEYCLOAK_ADMIN=#{ADMIN_USERNAME} KEYCLOAK_ADMIN_PASSWORD=#{ADMIN_PASSWORD}
      ),
      'HostConfig' => { 'PortBindings' => { '8080/tcp' => [{ 'HostPort' => port.to_s }] } }
    )
    self.docker_container = container
    self.docker_port = port
    container.start

    Timeout.timeout(180) do
      loop do
        res = Net::HTTP.get_response(URI("#{base_url}/realms/master"))
        break if res.code == "200"
      rescue SystemCallError, IOError, Net::ReadTimeout
        # not ready yet
      ensure
        sleep 1
      end
    end

    puts "image '#{image_id}' successfully launched as container '#{container.id[0, 12]}' listening on #{port}"
  rescue
    stop_keycloak_service
    raise
  end

  def stop_keycloak_service
    container = docker_container
    # already stopped
    return if container.blank?

    container.stop rescue nil
    container.delete(force: true)
    self.docker_container = nil
    self.docker_port = nil
    puts "container '#{container.id[0, 12]}' is deleted"
  end

  def created_realms
    @created_realms ||= []
  end

  def delete_created_realms
    created_realms.each do |realm|
      admin_request(Net::HTTP::Delete, "/admin/realms/#{realm}")
    rescue => e
      puts "[Warn] failed to delete realm '#{realm}': #{e}"
    end
    created_realms.clear
  end

  def admin_token
    res = Net::HTTP.post_form(
      URI("#{base_url}/realms/master/protocol/openid-connect/token"),
      grant_type: "password", client_id: "admin-cli", username: ADMIN_USERNAME, password: ADMIN_PASSWORD)
    raise "failed to get keycloak admin token: #{res.code} #{res.body}" unless res.code == "200"

    JSON.parse(res.body)["access_token"]
  end

  def admin_request(klass, path, json = nil)
    uri = URI("#{base_url}#{path}")
    req = klass.new(uri)
    req["Authorization"] = "Bearer #{admin_token}"
    if json
      req["Content-Type"] = "application/json"
      req.body = json.to_json
    end
    res = Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
    raise "keycloak admin api failed: #{klass.name} #{path}: #{res.code} #{res.body}" unless res.code.start_with?("2")

    res
  end

  module Helpers
    # SAML の NameID としてそのまま返されるユーザー名で、Keycloak の realm を作る。
    #
    # usernames:       Keycloak に登録するユーザー名（= シラサギが受け取る NameID）
    # issuers:         SP の entity ID（シラサギでは SAML の init の URL から "/init" を除いたもの）
    # sign_assertions: Assertion に署名するか（false にすると Response 全体にだけ署名する）
    def create_keycloak_realm(usernames:, issuers:, sign_assertions: true)
      realm = "realm-#{unique_id}"
      users = Array(usernames).uniq.map do |username|
        {
          username: username,
          email: username.include?("@") ? username : "#{username}@keycloak.example.jp",
          emailVerified: true, firstName: "Test", lastName: "User", enabled: true,
          credentials: [{ type: "password", value: SS::KeycloakSupport::USER_PASSWORD, temporary: false }]
        }
      end
      clients = Array(issuers).uniq.map do |issuer|
        {
          clientId: issuer, protocol: "saml", enabled: true, redirectUris: %w(*), frontchannelLogout: false,
          attributes: {
            "saml.assertion.signature" => sign_assertions.to_s,
            "saml.server.signature" => "true",
            "saml.client.signature" => "false",
            "saml.force.post.binding" => "true",
            "saml.authnstatement" => "true",
            "saml.signature.algorithm" => "RSA_SHA256",
            "saml_force_name_id_format" => "true",
            "saml_name_id_format" => "username"
          }
        }
      end

      SS::KeycloakSupport.admin_request(
        Net::HTTP::Post, "/admin/realms",
        realm: realm, enabled: true, duplicateEmailsAllowed: true, loginWithEmailAllowed: false,
        users: users, clients: clients)
      SS::KeycloakSupport.created_realms << realm
      realm
    end

    # SP（シラサギ）の entity ID。host は、ブラウザ（またはテスト）がシラサギへアクセスする URL のオリジン。
    # グループウェアのログイン画面から開始した場合も、SAML の init / consume は sns 側のパスを使うため entity ID は同じ。
    def keycloak_sp_issuers(filename, host:)
      ["#{host}#{sns_login_saml_path(id: filename)}".sub(/\/init$/, "")]
    end

    # Keycloak の realm を IdP とする Sys::Auth::Saml を作る。
    def create_keycloak_saml_auth(realm:, name: unique_id, filename: unique_id, **attrs)
      descriptor = Net::HTTP.get(URI("#{SS::KeycloakSupport.base_url}/realms/#{realm}/protocol/saml/descriptor"))
      tmp = Rails.root.join("tmp", "keycloak-#{realm}.xml")
      ::FileUtils.mkdir_p(tmp.dirname)
      ::File.write(tmp, descriptor)

      Fs::UploadedFile.create_from_file(tmp.to_s, basename: "spec") do |file|
        saml = Sys::Auth::Saml.new(name: name, filename: filename, **attrs)
        saml.in_metadata = file
        saml.save!
        saml
      end
    ensure
      ::FileUtils.rm_f(tmp) if tmp
    end

    # OpenID Connect の RP（シラサギ）をクライアントとして登録した Keycloak の realm を作る。
    #
    # usernames:     Keycloak に登録するユーザー名（メールアドレスでない場合は "#{username}@keycloak.example.jp" をメールアドレスとする）
    # client_id:     クライアント ID
    # client_secret: クライアントシークレット（認可コードフローのトークン要求で使う）
    # redirect_uris: シラサギのコールバックの URL
    def create_keycloak_oidc_realm(usernames:, client_id:, client_secret:, redirect_uris:)
      realm = "realm-#{unique_id}"
      users = Array(usernames).uniq.map do |username|
        {
          username: username,
          email: username.include?("@") ? username : "#{username}@keycloak.example.jp",
          emailVerified: true, firstName: "Test", lastName: "User", enabled: true,
          credentials: [{ type: "password", value: SS::KeycloakSupport::USER_PASSWORD, temporary: false }]
        }
      end
      client = {
        clientId: client_id, protocol: "openid-connect", enabled: true, publicClient: false,
        clientAuthenticatorType: "client-secret", secret: client_secret,
        redirectUris: Array(redirect_uris), frontchannelLogout: false,
        standardFlowEnabled: true, implicitFlowEnabled: true, directAccessGrantsEnabled: false
      }

      SS::KeycloakSupport.admin_request(
        Net::HTTP::Post, "/admin/realms",
        realm: realm, enabled: true, duplicateEmailsAllowed: true, loginWithEmailAllowed: false,
        users: users, clients: [client])
      SS::KeycloakSupport.created_realms << realm
      realm
    end

    # RP（シラサギ）のコールバックの URL。host は、ブラウザ（またはテスト）がシラサギへアクセスする URL のオリジン。
    def keycloak_oidc_redirect_uris(filename, host:)
      ["#{host}#{sns_login_open_id_connect_callback_path(id: filename)}"]
    end

    # Keycloak の realm を OP とする Sys::Auth::OpenIdConnect を作る。
    # 管理画面と同じように、realm のディスカバリー（.well-known/openid-configuration）を読み込んで設定する。
    def create_keycloak_oidc_auth(
      realm:, client_id:, client_secret:, response_type:, name: unique_id, filename: unique_id, scopes: %w(openid email),
      **attrs
    )
      discovery = Net::HTTP.get(URI("#{SS::KeycloakSupport.base_url}/realms/#{realm}/.well-known/openid-configuration"))
      tmp = Rails.root.join("tmp", "keycloak-#{realm}.json")
      ::FileUtils.mkdir_p(tmp.dirname)
      ::File.write(tmp, discovery)

      item = Fs::UploadedFile.create_from_file(tmp.to_s, basename: "spec", content_type: "application/json") do |file|
        auth = Sys::Auth::OpenIdConnect.new(
          name: name, filename: filename, client_id: client_id, in_client_secret: client_secret, **attrs)
        auth.in_discovery_file = file
        auth.save!
        auth
      end

      # ディスカバリーを読み込むと、response_type や scopes は OP がサポートするもので上書きされるので、改めて設定する
      item.in_discovery_file = nil
      item.response_type = response_type
      item.scopes = scopes
      item.save!
      item
    ensure
      ::FileUtils.rm_f(tmp) if tmp
    end

    # ブラウザを使わずに Keycloak へログインし、OP が RP のコールバックへ送ろうとする値を返す。
    # auth_url は、シラサギの OpenID Connect の init がリダイレクトした先。
    #
    # 戻り値: { method: :get または :post（response_mode=form_post の場合）, url: コールバックの URL,
    #          params: コールバックへ送られる値（クエリ・フラグメント・フォームのいずれかで送られるもの） }
    def keycloak_oidc_callback(auth_url, username, password = SS::KeycloakSupport::USER_PASSWORD)
      cookies = {}

      res = keycloak_http_request(Net::HTTP::Get.new(URI(auth_url)), cookies)
      login_form = Nokogiri::HTML(res.body).at_css("form#kc-form-login")
      raise "keycloak login form is not found: #{res.code} #{res.body}" if login_form.nil?

      req = Net::HTTP::Post.new(URI(login_form["action"]))
      req.set_form_data(username: username, password: password, credentialId: "")
      res = keycloak_http_request(req, cookies)
      if res["Location"].present?
        uri = URI(res["Location"])
        params = Rack::Utils.parse_query(uri.query).merge(Rack::Utils.parse_query(uri.fragment))
        return { method: :get, url: res["Location"], params: params }
      end

      # response_mode=form_post では、コールバックへ自動で POST するフォームを返す
      # （Keycloak は METHOD="POST" や TYPE="HIDDEN" のように大文字で出力するため、属性値は大文字・小文字を区別せずに比べる）
      post_form = Nokogiri::HTML(res.body).css("form").find { |form| form["method"].to_s.casecmp?("post") }
      raise "keycloak does not respond to the callback: #{res.code} #{res.body}" if post_form.nil?

      hidden_inputs = post_form.css("input").select { |input| input["type"].to_s.casecmp?("hidden") }
      params = hidden_inputs.to_h { |input| [input["name"], input["value"]] }
      { method: :post, url: post_form["action"], params: params }
    end

    # ブラウザで Keycloak のログインフォームに入力してログインする。
    def keycloak_login(username, password = SS::KeycloakSupport::USER_PASSWORD)
      within "form#kc-form-login" do
        fill_in "username", with: username
        fill_in "password", with: password
        find("#kc-login").click
      end
    end

    # ブラウザを使わずに Keycloak へログインし、IdP が SP へ POST しようとするフォームの内容を返す。
    # sso_url は、シラサギの SAML init がリダイレクトした先（SAMLRequest と RelayState を含む）。
    #
    # 戻り値: { action: SP の consume の URL, params: { "SAMLResponse" => ..., "RelayState" => ... } }
    def keycloak_saml_post_form(sso_url, username, password = SS::KeycloakSupport::USER_PASSWORD)
      cookies = {}

      res = keycloak_http_request(Net::HTTP::Get.new(URI(sso_url)), cookies)
      login_form = Nokogiri::HTML(res.body).at_css("form#kc-form-login")
      raise "keycloak login form is not found: #{res.code} #{res.body}" if login_form.nil?

      req = Net::HTTP::Post.new(URI(login_form["action"]))
      req.set_form_data(username: username, password: password, credentialId: "")
      res = keycloak_http_request(req, cookies)

      post_form = Nokogiri::HTML(res.body).at_css("form")
      raise "keycloak saml post form is not found: #{res.code} #{res.body}" if post_form.nil?

      params = post_form.css("input[type=hidden]").to_h { |input| [input["name"], input["value"]] }
      { action: post_form["action"], params: params.slice("SAMLResponse", "RelayState") }
    end

    def keycloak_http_request(req, cookies)
      req["Cookie"] = cookies.map { |k, v| "#{k}=#{v}" }.join("; ") if cookies.present?
      uri = req.uri
      res = Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
      Array(res.get_fields("set-cookie")).each do |set_cookie|
        name, value = set_cookie.split(";", 2).first.split("=", 2)
        cookies[name] = value
      end
      res
    end
  end
end

SS::KeycloakSupport.init
