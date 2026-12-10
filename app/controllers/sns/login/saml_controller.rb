class Sns::Login::SamlController < ApplicationController
  include Sns::BaseFilter
  include Sns::LoginFilter

  skip_before_action :verify_authenticity_token, raise: false, only: :consume
  skip_before_action :logged_in?
  before_action :set_item
  # 無効にした SAML 設定では、ログインを開始・完了させない（ログイン画面に表示されない設定の URL を直接開いた場合も含む）。
  # メタデータは公開を前提とした SP の情報で、無効にしている間も IdP 側の設定を作業できるよう、引き続き返す。
  before_action :check_enabled, except: :metadata

  model Sys::Auth::Saml

  # RelayState（SSOToken）を、init を実行したブラウザに紐付けるための Cookie。
  #
  # init でトークンごとに秘密値を Cookie に保存し、そのダイジェストをトークンに記録する。
  # ログインは次の 2 段階で完了させ、2 段階目で Cookie の秘密値を照合する。
  #
  #   1. POST consume: IdP からのクロスサイトの POST。SAML の応答を検証し、ログインの完了を待つトークンを作って、
  #      GET finish へリダイレクトする。クロスサイトの POST には SameSite=Lax の Cookie が付かないため、ここでは照合しない。
  #   2. GET finish: トップレベルの GET 遷移なので、クロスサイトから始まった遷移でも SameSite=Lax の Cookie が付く。
  #      ここで Cookie を照合し、一致した場合だけログインさせる。
  #
  # これにより、別のブラウザで発行されたトークンを使った応答（ログイン CSRF や、盗んだ応答の別ブラウザからの送信）を拒否する。
  # Cookie には SameSite=None が要らないため、http でも https でも、IdP での認証にかかる時間によらず動作する。
  BROWSER_BINDING_COOKIE_PREFIX = "_ss_saml_".freeze

  private

  def set_item
    return @item if instance_variable_defined?(:@item)
    @item = @model.find_by(filename: params[:id])
  end

  def check_enabled
    raise "404" if @item.state != "enabled"
  end

  def settings
    @settings ||= OneLogin::RubySaml::Settings.new.tap do |settings|
      settings.assertion_consumer_service_url = sns_login_saml_url(id: @item.filename).sub(/\/init$/, "/consume")
      settings.issuer = sns_login_saml_url(id: @item.filename).sub(/\/init$/, "")

      settings.idp_entity_id = @item.entity_id
      settings.name_identifier_format = @item.name_id_format
      settings.idp_sso_target_url = @item.sso_url
      settings.idp_slo_target_url = @item.slo_url
      settings.idp_cert = SS::Crypto.decrypt(@item.x509_cert)
      settings.idp_cert_fingerprint = @item.fingerprint
      # Response 全体の署名だけでなく、Assertion そのものに署名があることを必須にする
      settings.security[:want_assertions_signed] = true if @item.want_assertions_signed?
      settings.force_authn = true if @item.force_authn?
      settings.authn_context = @model::AUTHN_CONTEXT_MAP.fetch(@item.authn_context.to_s, @model::DEFAULT_AUTHN_CONTEXT)
    end
  end

  # 署名で保護された Assertion に、要求した AuthnRequest への応答として有効な SubjectConfirmationData があるかを確認する。
  #
  # response.in_response_to が返すのは外側の <samlp:Response> の InResponseTo で、IdP が Assertion にだけ署名する構成では
  # 改ざんできる。また ruby-saml は SubjectConfirmationData に InResponseTo がない場合は照合しない。そのため、盗んだ
  # Assertion（IdP 起点 SSO で発行されたものなど、InResponseTo を含まないもの）を、攻撃者が自分で init して得た
  # AuthnRequest の ID を InResponseTo に設定した Response で包み直して送ると、受理されてしまう。
  #
  # SAML 2.0 Profiles 4.1.4.2 では、AuthnRequest への応答である bearer の SubjectConfirmationData は
  # InResponseTo を含まなければならない（MUST）とされているため、これを必須にする。
  #
  # InResponseTo・有効期間（NotBefore, NotOnOrAfter）・Recipient は、同じ SubjectConfirmationData でまとめて確認する。
  # ruby-saml はいずれか 1 つの要素が条件を満たせば成功とするため、要素ごとに別々に確認すると、
  # 「InResponseTo はないが期限内の要素」と「InResponseTo は一致するが期限切れの要素」の組み合わせを受け入れてしまう。
  def signed_assertion_in_response_to?(response, request_id)
    # 署名済み Assertion（または署名済み Response 直下の Assertion）だけを対象にする。
    # 文書全体を探すと、署名の外側に差し込まれた偽の要素を拾ってしまうため。
    nodes = response.send(:xpath_from_signed_assertion, "/a:Subject/a:SubjectConfirmation")
    now = Time.now.utc
    found = nodes.any? do |subject_confirmation|
      method = subject_confirmation.attributes["Method"]
      next false if method.present? && method != "urn:oasis:names:tc:SAML:2.0:cm:bearer"

      data = REXML::XPath.first(
        subject_confirmation, "a:SubjectConfirmationData", { "a" => OneLogin::RubySaml::Response::ASSERTION })
      next false if data.nil?

      valid_subject_confirmation_data?(response, data, request_id, now)
    end
    unless found
      Rails.logger.warn do
        "No valid SubjectConfirmationData with InResponseTo matching #{request_id} in the signed assertion"
      end
    end
    found
  rescue => e
    Rails.logger.warn { "Failed to read SubjectConfirmationData: #{e.class}: #{e.message}" } rescue nil
    false
  end

  # 1 つの SubjectConfirmationData が、InResponseTo・有効期間・Recipient のすべてを満たすかを返す。
  # 有効期間と Recipient の判定は ruby-saml の validate_subject_confirmation に合わせる（属性がない場合は確認しない）。
  def valid_subject_confirmation_data?(response, data, request_id, now)
    attrs = data.attributes
    return false if attrs["InResponseTo"] != request_id

    drift = response.send(:allowed_clock_drift)
    not_before = response.send(:parse_time, data, "NotBefore")
    return false if not_before && now < not_before - drift

    not_on_or_after = response.send(:parse_time, data, "NotOnOrAfter")
    return false if not_on_or_after && now >= not_on_or_after + drift

    recipient = attrs["Recipient"]
    return false if recipient && recipient != response.settings.assertion_consumer_service_url

    true
  end

  # トークンが、この SAML 設定（@item）で発行されたものかを返す。
  # init・consume・finish のすべてを同じ設定で行ったログインだけを完了させ、
  # 無効にした設定で始めたログインを、別の有効な設定の consume や finish で完了させないようにする。
  def issued_by_item?(token)
    token.auth_setting_type == @item.class.name && token.auth_setting_id == @item.id
  end

  def browser_binding_cookie_name(relay_state)
    "#{BROWSER_BINDING_COOKIE_PREFIX}#{relay_state}"
  end

  def browser_binding_cookie_path
    sns_login_saml_path(id: @item.filename).sub(/\/init$/, "")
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
    name = browser_binding_cookie_name(pending_token.saml_relay_state)
    secret = cookies[name]
    cookies.delete(name, browser_binding_cookie_options)
    pending_token.browser_binding_match?(secret)
  end

  def authorize_failure
    Rails.logger.debug { "authorize failure" }
    raise "403"
  end

  public

  def init
    @request_url ||= ::Addressable::URI.parse(request.url)

    request = OneLogin::RubySaml::Authrequest.new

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

    # AuthnRequest の ID を RelayState と紐づけて保存し、consume で InResponseTo と照合する
    # RelayState を、このブラウザだけが持つ秘密値（Cookie）と紐付ける
    browser_secret = SecureRandom.urlsafe_base64(32)
    sso_token = SS::SSOToken.create_token!(
      ref: ref, login_path: login_path, saml_request_id: request.request_id,
      browser_binding_digest: SS::SSOToken.digest_browser_binding(browser_secret), auth_setting: @item)
    bind_browser(sso_token, browser_secret)
    redirect_to(request.create(settings, RelayState: sso_token.token, ForceAuthn: "true"))
  end

  def consume
    state = params[:RelayState]
    raise "404" if state.blank?

    # 取得と削除を不可分に行い、同じ RelayState を並行して使い回せないようにする
    sso_token = SS::SSOToken.where(token: state).find_one_and_delete
    raise "404" if sso_token.blank?
    raise "404" unless sso_token.available?
    # AuthnRequest の ID が記録されていないトークン（SP が発行した要求に対応しない応答）は受け付けない
    raise "404" if sso_token.saml_request_id.blank?
    # 別の SAML 設定の init で発行されたトークン（RelayState）は受け付けない
    raise "404" unless issued_by_item?(sso_token)

    # InResponseTo が、このトークンを発行した AuthnRequest の ID と一致する応答だけを受け付ける。
    # 外側の Response だけでなく、署名で保護された Assertion の SubjectConfirmationData の InResponseTo も照合する。
    # トークンは 1 回しか使えないため、同じアサーションの再送（リプレイ）や、
    # IdP 起点（未要求）のアサーションの持ち込みもここで拒否される。
    response = OneLogin::RubySaml::Response.new(params[:SAMLResponse], matches_request_id: sso_token.saml_request_id)
    response.settings = settings

    if !response.is_valid? || response.in_response_to != sso_token.saml_request_id ||
       !signed_assertion_in_response_to?(response, sso_token.saml_request_id)
      Rails.logger.warn { "Failed to validate SAMLResponse:\n  #{response.errors.join("\n  ")}" } rescue nil
      render_login nil, nil, alert: response.status_message.presence
      return
    end

    user = SS::User.uid_or_email(response.nameid).and_enabled.and_unlocked.first
    if user.blank?
      Rails.logger.info { "#{response.nameid}: user not found" }
      render_login nil, nil
      return
    end

    # ここではまだログインさせない。init を実行したブラウザかどうかを finish で照合してからログインさせる。
    pending_token = SS::SSOToken.create_token!(
      ref: sso_token.ref, login_path: sso_token.login_path, browser_binding_digest: sso_token.browser_binding_digest,
      saml_relay_state: sso_token.token, saml_user_id: user.id, auth_setting: @item)
    redirect_to sns_login_saml_finish_path(id: @item.filename, handle: pending_token.token), status: :see_other
  end

  def finish
    handle = params[:handle].to_s
    raise "404" if handle.blank?

    # 取得と削除を不可分に行い、同じ handle を使い回せないようにする。
    # consume で応答の検証に成功したトークン（saml_user_id を持つもの）だけを対象にする。
    pending_token = SS::SSOToken.where(token: handle, :saml_user_id.exists => true).find_one_and_delete
    raise "404" if pending_token.blank?
    raise "404" unless pending_token.available?

    # 別の SAML 設定の consume で作られたトークン（handle）は受け付けない
    raise "404" unless issued_by_item?(pending_token)

    # init を実行したブラウザ以外での完了（ログイン CSRF など）は受け付けない
    unless browser_bound?(pending_token)
      Rails.logger.warn { "SAML login was completed in a browser other than the one that initiated the login" } rescue nil
      render_login nil, nil
      return
    end

    # consume から finish までの間に、利用者が無効化・ロックされた場合を考慮して、もう一度確認する
    user = SS::User.where(id: pending_token.saml_user_id).and_enabled.and_unlocked.first
    if user.blank?
      Rails.logger.info { "#{pending_token.saml_user_id}: user not found" } rescue nil
      render_login nil, nil
      return
    end

    # "ref" is a path to redirect after user is successfully logged in
    params[:ref] = pending_token.ref
    # "login_path" is a path to redirect after user is logged out
    render_login user, nil, session: true, login_path: pending_token.login_path || sns_login_path
  end

  def metadata
    meta = OneLogin::RubySaml::Metadata.new
    render :xml => meta.generate(settings), content_type: "application/samlmetadata+xml"
  end
end
