require 'json/jwt'

class Sns::Login::OpenIdConnectController < ApplicationController
  include Sns::BaseFilter
  include Sns::LoginFilter

  # response_mode=form_post では、IdP からクロスサイトでコールバックへ POST される（CSRF トークンを含まない）。
  # state（SSO トークン）と nonce、finish での Cookie の照合で、要求と応答、ブラウザの対応を確認する。
  skip_before_action :verify_authenticity_token, raise: false, only: :callback
  skip_before_action :logged_in?
  before_action :set_item
  # 無効にした設定では、ログインを開始・完了させない（ログイン画面に表示されない設定の URL を直接開いた場合も含む）。
  # テスト用の IdP のモック（implicit など）は対象外とする。
  before_action :check_enabled, only: %i[init callback finish]

  model Sys::Auth::OpenIdConnect

  layout "ss/login"
  navi_view nil

  # state（SSOToken）を、init を実行したブラウザに紐付けるための Cookie。
  #
  # init でトークンごとに秘密値を Cookie に保存し、そのダイジェストをトークンに記録する。
  # ログインは次の 2 段階で完了させ、2 段階目で Cookie の秘密値を照合する。
  #
  #   1. callback: IdP からの応答を検証し、ログインの完了を待つトークンを作って、GET finish へリダイレクトする。
  #      response_mode=form_post では IdP からのクロスサイトの POST になり、SameSite=Lax の Cookie（セッションを含む）が
  #      付かないため、ここではブラウザを照合しない。
  #   2. GET finish: トップレベルの GET 遷移なので、クロスサイトから始まった遷移でも SameSite=Lax の Cookie が付く。
  #      ここで Cookie を照合し、一致した場合だけログインさせる。
  #
  # これにより、response_mode（query, fragment, form_post）によらず、別のブラウザで発行された state を使った応答
  # （ログイン CSRF や、盗んだ応答の別ブラウザからの送信）を拒否する。
  BROWSER_BINDING_COOKIE_PREFIX = "_ss_oid_".freeze

  private

  def set_item
    return @item if instance_variable_defined?(:@item)
    @item = @model.find_by(filename: params[:id])
  end

  def check_enabled
    raise "404" if @item.state != "enabled"
  end

  # パラメータで指定された、ログイン後・ログアウト後の遷移先の URL を、信頼できるものだけに絞って返す。
  def trusted_url_param(name)
    url = params[name].try { |value| value.to_s }
    return if url.blank?

    @request_url ||= ::Addressable::URI.parse(request.url)
    url = ::Addressable::URI.join(@request_url, url) rescue nil
    url = normalize_url(url) if url.present?
    return if url.blank? || !trusted_url?(url)

    url.to_s
  end

  # トークンが、この設定（@item）で発行されたものかを返す。
  # init・callback・finish のすべてを同じ設定で行ったログインだけを完了させ、
  # 無効にした設定や別の設定で始めたログインを、この設定の callback や finish で完了させないようにする。
  def issued_by_item?(sso_token)
    sso_token.auth_setting_type == @item.class.name && sso_token.auth_setting_id == @item.id
  end

  # state に対応する SSO トークンを取得すると同時に削除し、この設定で発行されたものであることを確認する。
  # 取得と削除を不可分に行い、同じ state を使い回した（リプレイした）コールバックを受け付けないようにする。
  # init で発行したトークン（nonce を持つもの）だけを対象にし、finish を待つトークンを state として使えないようにする。
  # 確認できない場合は nil を返す（後続の検証で state の不一致として拒否される）。
  def consume_sso_token(state)
    return if state.blank?

    sso_token = SS::SSOToken.where(token: state.to_s, :oidc_nonce.exists => true).find_one_and_delete
    return if sso_token.blank?

    unless issued_by_item?(sso_token)
      Rails.logger.warn { "OpenID Connect state was issued by another setting" } rescue nil
      return
    end

    sso_token
  end

  def browser_binding_cookie_name(state)
    "#{BROWSER_BINDING_COOKIE_PREFIX}#{state}"
  end

  def browser_binding_cookie_path
    sns_login_open_id_connect_path(id: @item.filename).sub(/\/init$/, "")
  end

  def browser_binding_cookie_options
    # SameSite=Strict の Cookie は、クロスサイトから始まった遷移（IdP からの POST とそのリダイレクト）では送られないため、
    # 設定によらず Lax にする。
    options = { path: browser_binding_cookie_path, httponly: true, same_site: :lax }
    options[:secure] = true if request.ssl? || SS.config.ss.session["secure"]
    options
  end

  def bind_browser(sso_token, secret)
    cookies[browser_binding_cookie_name(sso_token.token)] = browser_binding_cookie_options.merge(
      value: secret, expires: Sys::Auth::Base::READY_STATE_EXPIRES_IN.seconds.from_now)
  end

  # Cookie の秘密値がトークンと一致するかを返す。Cookie は 1 回しか使わないので、照合後に削除する。
  def browser_bound?(pending_token)
    name = browser_binding_cookie_name(pending_token.oidc_state)
    secret = cookies[name]
    cookies.delete(name, browser_binding_cookie_options)
    pending_token.browser_binding_match?(secret)
  end

  def authorization_code_flow_callback
    core_resp = params.permit(:state, :code, :error, :error_description)
    if core_resp[:error]
      Rails.logger.warn { "#{core_resp[:error]}:#{core_resp[:error_description]}" }
      raise "403"
    end

    sso_token = consume_sso_token(core_resp[:state])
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

    sso_token = consume_sso_token(core_resp[:state])
    auth_resp = core_resp.merge(cur_item: @item, sso_token: sso_token)
    @resp = Sys::Auth::OpenIdConnect::ImplicitFlowResponse.new(auth_resp)
    unless @resp.valid?
      Rails.logger.warn { @resp.errors.full_messages.join("\n") }
      raise "403"
    end
  end

  public

  def init
    # state（SSO トークン）に、nonce と、このブラウザだけが持つ秘密値（Cookie）のダイジェストを記録する
    nonce = SecureRandom.hex(24)
    browser_secret = SecureRandom.urlsafe_base64(32)
    sso_token = SS::SSOToken.create_token!(
      ref: trusted_url_param(:ref), login_path: trusted_url_param(:login_path), auth_setting: @item,
      oidc_nonce: nonce, browser_binding_digest: SS::SSOToken.digest_browser_binding(browser_secret))
    bind_browser(sso_token, browser_secret)

    auth_query = {
      client_id: @item.client_id,
      redirect_uri: @item.redirect_uri(request.protocol, request.host_with_port),
      response_type: @item.response_type || @item.default_response_type,
      nonce: nonce,
      scope: @item.scopes.join(" ") || @item.default_scopes.join(" "),
      state: sso_token.token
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

    # ここではまだログインさせない。init を実行したブラウザかどうかを finish で照合してからログインさせる。
    sso_token = @resp.sso_token
    pending_token = SS::SSOToken.create_token!(
      ref: sso_token.ref, login_path: sso_token.login_path, browser_binding_digest: sso_token.browser_binding_digest,
      oidc_state: sso_token.token, oidc_user_id: user.id, auth_setting: @item)
    redirect_to sns_login_open_id_connect_finish_path(id: @item.filename, handle: pending_token.token), status: :see_other
  end

  def finish
    handle = params[:handle].to_s
    raise "404" if handle.blank?

    # 取得と削除を不可分に行い、同じ handle を使い回せないようにする。
    # callback で応答の検証に成功したトークン（oidc_user_id を持つもの）だけを対象にする。
    pending_token = SS::SSOToken.where(token: handle, :oidc_user_id.exists => true).find_one_and_delete
    raise "404" if pending_token.blank?
    raise "404" unless pending_token.available?

    # 別の設定の callback で作られたトークン（handle）は受け付けない
    raise "404" unless issued_by_item?(pending_token)

    # init を実行したブラウザ以外での完了（ログイン CSRF など）は受け付けない
    unless browser_bound?(pending_token)
      Rails.logger.warn do
        "OpenID Connect login was completed in a browser other than the one that initiated the login"
      end rescue nil
      render_login nil, nil
      return
    end

    # callback から finish までの間に、利用者が無効化・ロックされた場合を考慮して、もう一度確認する
    user = SS::User.where(id: pending_token.oidc_user_id).and_enabled.and_unlocked.first
    if user.blank?
      Rails.logger.info { "#{pending_token.oidc_user_id}: user not found" } rescue nil
      render_login nil, nil
      return
    end

    # "ref" is a path to redirect after user is successfully logged in
    params[:ref] = pending_token.ref
    # "login_path" is a path to redirect after user is logged out
    render_login user, nil, session: true, login_path: pending_token.login_path || sns_login_path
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
  end
end
