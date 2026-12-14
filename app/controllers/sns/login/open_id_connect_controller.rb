require 'json/jwt'

class Sns::Login::OpenIdConnectController < ApplicationController
  include Sns::BaseFilter
  include Sns::LoginFilter

  skip_before_action :logged_in?
  before_action :set_item
  # 無効にした設定では、ログインを開始・完了させない（ログイン画面に表示されない設定の URL を直接開いた場合も含む）。
  # テスト用の IdP のモック（implicit など）は対象外とする。
  before_action :check_enabled, only: %i[init callback]

  model Sys::Auth::OpenIdConnect

  layout "ss/login"
  navi_view nil

  private

  def set_item
    return @item if instance_variable_defined?(:@item)
    @item = @model.find_by(filename: params[:id])
  end

  def check_enabled
    raise "404" if @item.state != "enabled"
  end

  def nonce
    @nonce ||= begin
      nonce = SecureRandom.hex(24)
      session['ss.sso.nonce'] = nonce
      nonce
    end
  end

  def state
    @state ||= begin
      @request_url ||= ::Addressable::URI.parse(request.url)

      # "ref" is a path to redirect after user is successfully logged in
      ref = params[:ref].try { |ref| ref.to_s }
      if ref.present?
        ref = ::Addressable::URI.join(@request_url, ref) rescue nil
      end
      ref = normalize_url(ref) if ref.present?
      if ref.present?
        ref = nil unless trusted_url?(ref)
      end
      ref = ref.to_s if ref.present?

      # "login_path" is a path to redirect after user is logged out
      login_path = params[:login_path].try { |path| path.to_s }
      if login_path.present?
        login_path = ::Addressable::URI.join(@request_url, login_path) rescue nil
      end
      login_path = normalize_url(login_path) if login_path.present?
      if login_path.present?
        login_path = nil unless trusted_url?(login_path)
      end
      login_path = login_path.to_s if login_path.present?

      # state を、この設定（@item）と、init を実行したブラウザ（セッションに保存した nonce）に紐付ける
      sso_token = SS::SSOToken.create_token!(
        ref: ref, login_path: login_path, auth_setting: @item,
        browser_binding_digest: SS::SSOToken.digest_browser_binding(nonce))
      sso_token.token
    end
  end

  # state に対応する SSO トークンを取得すると同時に削除する。
  # 取得と削除を不可分に行い、同じ state を使い回した（リプレイした）コールバックを受け付けないようにする。
  def consume_sso_token(state)
    return if state.blank?
    SS::SSOToken.where(token: state.to_s).find_one_and_delete
  end

  # トークンが、この設定（@item）で発行されたものかを返す。
  # 無効にした設定や別の設定の init で発行された state を、この設定のコールバックで受け付けないようにする。
  def issued_by_item?(sso_token)
    sso_token.auth_setting_type == @item.class.name && sso_token.auth_setting_id == @item.id
  end

  # state が、init を実行したブラウザで使われたかを返す。
  # init でセッションに保存した nonce のダイジェストをトークンに記録しているので、セッションの nonce と照合する。
  # 別のブラウザで発行された state を使ったコールバック（ログイン CSRF など）を、IdP へのトークン要求より前に拒否する。
  def browser_bound?(sso_token, session_nonce)
    sso_token.browser_binding_match?(session_nonce)
  end

  # state に対応する SSO トークンを取得・削除し、この設定とこのブラウザで発行されたものであることを確認する。
  # 確認できない場合は nil を返す（後続の検証で state の不一致として拒否される）。
  def consume_and_verify_sso_token(state, session_nonce)
    sso_token = consume_sso_token(state)
    return if sso_token.blank?

    unless issued_by_item?(sso_token)
      Rails.logger.warn { "OpenID Connect state was issued by another setting" } rescue nil
      return
    end
    unless browser_bound?(sso_token, session_nonce)
      Rails.logger.warn { "OpenID Connect state was used in a browser other than the one that initiated the login" } rescue nil
      return
    end

    sso_token
  end

  def authorization_code_flow_callback
    core_resp = params.permit(:state, :code, :error, :error_description)
    if core_resp[:error]
      Rails.logger.warn { "#{core_resp[:error]}:#{core_resp[:error_description]}" }
      raise "403"
    end

    # nonce は 1 回しか使わないので、検証の成否によらずセッションから取り除く
    session_nonce = session.delete('ss.sso.nonce')
    sso_token = consume_and_verify_sso_token(core_resp[:state], session_nonce)
    auth_resp = core_resp.merge(
      cur_item: @item,
      redirect_uri: @item.redirect_uri(request.protocol, request.host_with_port),
      sso_token: sso_token)
    token_req = Sys::Auth::OpenIdConnect::TokenRequest.new(auth_resp)
    if token_req.invalid?
      Rails.logger.warn { token_req.errors.full_messages.join("\n") }
      raise "403"
    end

    @resp = token_req.execute
    if @resp.nil?
      Rails.logger.warn { token_req.errors.full_messages.join("\n") }
      raise "403"
    end
    @resp.session_nonce = session_nonce
    if @resp.invalid?
      Rails.logger.warn { @resp.errors.full_messages.join("\n") }
      raise "403"
    end
  end

  def implicit_flow_callback
    core_resp = params.permit(:state, :id_token, :error, :error_description)
    if core_resp[:error]
      Rails.logger.warn { "#{core_resp[:error]}:#{core_resp[:error_description]}" }
      raise "403"
    end

    if request.get? && core_resp.blank?
      render template: 'sns/login/open_id_connect/implicit_flow_post_back', layout: false
      return
    end

    # nonce は 1 回しか使わないので、検証の成否によらずセッションから取り除く
    session_nonce = session.delete('ss.sso.nonce')
    sso_token = consume_and_verify_sso_token(core_resp[:state], session_nonce)
    auth_resp = core_resp.merge(
      cur_item: @item,
      sso_token: sso_token,
      session_nonce: session_nonce)
    @resp = Sys::Auth::OpenIdConnect::ImplicitFlowResponse.new(auth_resp)
    unless @resp.valid?
      Rails.logger.warn { @resp.errors.full_messages.join("\n") }
      raise "403"
    end
  end

  public

  def init
    auth_query = {
      client_id: @item.client_id,
      # redirect_uri: "#{request.protocol}#{request.host_with_port}/.mypage/login/oid/#{@item.filename}/callback",
      redirect_uri: @item.redirect_uri(request.protocol, request.host_with_port),
      response_type: @item.response_type || @item.default_response_type,
      nonce: nonce,
      scope: @item.scopes.join(" ") || @item.default_scopes.join(" "),
      state: state
    }
    auth_query[:max_age] = @item.max_age if @item.max_age.present?
    auth_query[:response_mode] = @item.response_mode if @item.response_mode.present?
    url = "#{@item.auth_url}?#{auth_query.to_query}"
    redirect_to url
  end

  def callback
    if @item.code_flow?
      authorization_code_flow_callback
    elsif @item.implicit_flow?
      implicit_flow_callback
    else
      raise "404"
    end

    return unless @resp

    user = SS::User.uid_or_email(@resp.id).and_enabled.and_unlocked.first
    if user.blank?
      Rails.logger.info { "#{@resp.id}: user not found" }
      render_login nil, nil
      return
    end

    # "ref" is a path to redirect after user is successfully logged in
    params[:ref] = @resp.sso_token.ref
    # "login_path" is a path to redirect after user is logged out
    render_login user, nil, session: true, login_path: @resp.sso_token.login_path || sns_login_path
  end

  if Rails.env.test?
    #
    # mock methods for test
    #
    def implicit
      redirect_uri = ::Addressable::URI.parse(params[:redirect_uri].to_s)
      claims = {
        # required claims
        iss: @item.issuer,
        sub: @item.filename,
        aud: @item.client_id,
        exp: (Time.zone.now + 1.hour).to_i,
        iat: Time.zone.now.to_i,
        nonce: params[:nonce],
        # optional claims to identify user
        email: @item.text.try { |s| s.strip }
      }
      id_token = JSON::JWT.new(claims)
      id_token = id_token.sign(SS::Crypto.decrypt(@item.client_secret))

      resp = {
        id_token: id_token.to_s,
        state: params[:state]
      }
      # response_mode に fragment を指定された場合は、多くの IdP と同じようにフラグメントで返す
      separator = params[:response_mode] == "fragment" ? "#" : "?"
      redirect_to "#{redirect_uri}#{separator}#{resp.to_query}"
    end

    cattr_accessor :last_nonce

    def authorization_code
      redirect_uri = ::Addressable::URI.parse(params[:redirect_uri].to_s)
      self.class.last_nonce = params[:nonce]
      resp = {
        code: SecureRandom.hex(24),
        state: params[:state]
      }
      redirect_to "#{redirect_uri}?#{resp.to_query}"
    end

    def authorization_token
      claims = {
        # required claims
        iss: @item.issuer,
        sub: @item.filename,
        aud: @item.client_id,
        exp: (Time.zone.now + 1.hour).to_i,
        iat: Time.zone.now.to_i,
        nonce: self.class.last_nonce,
        # optional claims to identify user
        email: @item.text.try { |s| s.strip }
      }
      id_token = JSON::JWT.new(claims)
      id_token = id_token.sign(SS::Crypto.decrypt(@item.client_secret))

      resp = {
        access_token: SecureRandom.hex(24),
        token_type: "Bearer",
        refresh_token: SecureRandom.hex(24),
        expires_in: 3600,
        id_token: id_token.to_s
      }

      render json: resp, status: :ok
    end
  end
end
