require 'spec_helper'

# OpenID Connect のログインが、init を実行したブラウザでだけ完了することを確認する。
#
# ログインは 2 段階で完了する。
#   1. callback: IdP からの応答（state, id_token など）を検証し、GET finish へリダイレクトする（Cookie は照合しない）。
#      response_mode=form_post では IdP からのクロスサイトの POST になり、SameSite=Lax の Cookie が付かないため。
#   2. GET finish: init で保存した Cookie の秘密値を照合し、一致した場合だけログインさせる
#
# IdP が正規に発行した応答であっても、init を実行したブラウザ以外で完了しようとしたもの（ログイン CSRF で被害者のブラウザから
# 送らせた応答や、盗んだ応答を攻撃者のブラウザから送ったもの）は受け付けない。
describe "sns/login/open_id_connect#finish", type: :request, dbscope: :example do
  let(:host) { "www.example.com" }
  let!(:auth) { create_auth }
  let!(:auth2) { create_auth }

  def create_auth
    item = Sys::Auth::OpenIdConnect.create!(
      name: unique_id, filename: unique_id, text: sys_user.email,
      client_id: unique_id, in_client_secret: unique_id,
      issuer: "http://#{unique_id}.example.jp", response_type: "id_token"
    )
    item.auth_url = sns_login_open_id_connect_implicit_url(protocol: "http", host: host, id: item.filename)
    item.save!
    item
  end

  def binding_cookie_name(state)
    "_ss_oid_#{state}"
  end

  def set_cookie_header_of(name)
    Array(response.headers["Set-Cookie"]).flat_map { |v| v.split("\n") }.find { |v| v.start_with?("#{name}=") }
  end

  # init から IdP（モック）を経て、コールバックへ送られる値（id_token と state）を得る
  def callback_params(item = auth)
    get sns_login_open_id_connect_path(id: item.filename)
    expect(response.status).to eq 302

    get response.location
    expect(response.status).to eq 302
    Rack::Utils.parse_query(URI(response.location).query)
  end

  # IdP から response_mode=form_post でコールバックへ POST されたとする
  def post_callback(params, item = auth)
    post sns_login_open_id_connect_callback_path(id: item.filename), params: params
  end

  # callback が finish へリダイレクトしたことを確認し、finish の URL を返す
  def expect_redirect_to_finish(item = auth)
    expect(response.status).to eq 303
    location = URI(response.location)
    expect(location.path).to eq "/.mypage/login/oid/#{item.filename}/finish"
    location.request_uri
  end

  def logged_in?
    get sns_mypage_path
    response.status == 200
  end

  it "records the setting, the nonce and the browser binding on the state" do
    params = callback_params
    state = params["state"]
    sso_token = SS::SSOToken.find_by(token: state)
    expect(sso_token.auth_setting_type).to eq auth.class.name
    expect(sso_token.auth_setting_id).to eq auth.id
    expect(sso_token.oidc_nonce).to be_present
    expect(cookies[binding_cookie_name(state)]).to be_present
    # トークンには秘密値そのものではなく、ダイジェストだけを保存する
    expect(sso_token.browser_binding_digest).to be_present
    expect(sso_token.browser_binding_digest).not_to eq cookies[binding_cookie_name(state)]
  end

  context "when the login is completed in the browser which initiated it" do
    it do
      params = callback_params
      state = params["state"]

      post_callback(params)
      finish_url = expect_redirect_to_finish
      # callback の時点ではまだログインしていない
      expect(logged_in?).to be_falsey

      get finish_url
      expect(response.status).to eq 302
      # 使い終わった Cookie は削除される
      expect(cookies[binding_cookie_name(state)]).to be_blank
      expect(logged_in?).to be_truthy
      expect(SS::SSOToken.count).to eq 0
    end
  end

  # IdP からのクロスサイトの POST には SameSite=Lax の Cookie（セッションの Cookie を含む）が付かない。
  # callback が Cookie に頼らずに成功し、IdP での認証に時間がかかっても、トップレベルの GET 遷移である finish で
  # ログインを完了できることを確認する。
  context "when the cookies are not sent with the cross-site POST from the IdP" do
    it do
      params = callback_params
      jar = cookies.to_hash

      # IdP での認証に 5 分かかったとする（トークンの有効期限は 10 分）
      Timecop.travel(5.minutes.from_now) do
        # クロスサイトの POST には Cookie が付かない
        jar.each_key { |name| cookies.delete(name) }
        post_callback(params)
        finish_url = expect_redirect_to_finish

        # finish へのトップレベルの GET 遷移には、SameSite=Lax の Cookie が付く
        jar.each { |name, value| cookies[name] = value }
        get finish_url
        expect(response.status).to eq 302
        expect(logged_in?).to be_truthy
      end
    end
  end

  context "when a victim's browser is made to post a response the attacker obtained (login CSRF)" do
    it do
      # 攻撃者が自分のブラウザで init し、IdP で認証して正規の応答を得たとする
      params = callback_params

      # 被害者のブラウザ（Cookie を持たない）から送らせる
      reset!
      post_callback(params)
      get expect_redirect_to_finish
      expect(response.status).to eq 200
      expect(logged_in?).to be_falsey
      # 照合に失敗したトークンも再利用できない
      expect(SS::SSOToken.count).to eq 0
    end
  end

  context "when a victim's browser is made to open the finish URL the attacker obtained (login CSRF)" do
    it do
      # 攻撃者が自分のブラウザで callback まで済ませ、finish の URL を得たとする
      post_callback(callback_params)
      finish_url = expect_redirect_to_finish

      # 被害者のブラウザ（自分でも init 済みで、別の state の Cookie を持つ）で開かせる
      reset!
      callback_params
      get finish_url
      expect(response.status).to eq 200
      expect(logged_in?).to be_falsey
    end
  end

  context "when the browser has a cookie whose secret does not match" do
    it do
      params = callback_params
      cookies[binding_cookie_name(params["state"])] = SecureRandom.urlsafe_base64(32)

      post_callback(params)
      get expect_redirect_to_finish
      expect(response.status).to eq 200
      expect(logged_in?).to be_falsey
    end
  end

  context "when the finish URL is opened twice" do
    it do
      params = callback_params
      secret = cookies[binding_cookie_name(params["state"])]
      post_callback(params)
      finish_url = expect_redirect_to_finish
      get finish_url
      expect(response.status).to eq 302

      # 攻撃者が finish の URL と Cookie を盗んで、別のブラウザから開いたとする
      reset!
      cookies[binding_cookie_name(params["state"])] = secret
      get finish_url
      expect(response.status).to eq 404
      expect(logged_in?).to be_falsey
    end
  end

  context "when the state of init is used as the handle of finish" do
    it do
      # callback で応答の検証に成功していないトークンでは、ログインを完了できない
      params = callback_params
      get sns_login_open_id_connect_finish_path(id: auth.filename), params: { handle: params["state"] }
      expect(response.status).to eq 404
      expect(logged_in?).to be_falsey
    end
  end

  context "when the handle of finish is used as the state of callback" do
    it do
      post_callback(callback_params)
      handle = Rack::Utils.parse_query(URI(expect_redirect_to_finish).query)["handle"]

      # finish を待つトークンには nonce がないため、callback では使えない
      params = callback_params
      post_callback(params.merge("state" => handle))
      expect(response.status).to eq 403
      expect(logged_in?).to be_falsey
      expect(SS::SSOToken.where(token: handle).count).to eq 1
    end
  end

  context "when the state was issued by another setting" do
    it do
      # auth2 で init して得た state を、auth のコールバックに送る
      params = callback_params(auth2)

      post_callback(params)
      expect(response.status).to eq 403
      expect(logged_in?).to be_falsey
      # state は消費済みなので、本来の設定でも使えない
      expect(SS::SSOToken.where(token: params["state"]).count).to eq 0
    end
  end

  context "when the handle of finish was issued by another setting" do
    it do
      post_callback(callback_params(auth2), auth2)
      finish_url = expect_redirect_to_finish(auth2)

      get finish_url.sub("/oid/#{auth2.filename}/", "/oid/#{auth.filename}/")
      expect(response.status).to eq 404
      expect(logged_in?).to be_falsey
    end
  end

  context "when the user is locked between callback and finish" do
    it do
      post_callback(callback_params)
      finish_url = expect_redirect_to_finish

      sys_user.set(lock_state: "locked")
      get finish_url
      expect(response.status).to eq 200
      expect(logged_in?).to be_falsey
    end
  end

  context "cookie attributes" do
    context "with http" do
      it do
        get sns_login_open_id_connect_path(id: auth.filename)
        state = Rack::Utils.parse_query(URI(response.location).query)["state"]
        header = set_cookie_header_of(binding_cookie_name(state))
        expect(header).to be_present
        expect(header).to match(/path=\/\.mypage\/login\/oid\/#{auth.filename}(;|$)/i)
        expect(header).to match(/httponly/i)
        # finish へのトップレベルの GET 遷移で送られれば十分なので、SameSite=Lax でよい（SameSite=None は要らない）
        expect(header).to match(/samesite=lax/i)
        expect(header).not_to match(/secure/i)
      end
    end

    context "with https" do
      it do
        https_host = "https://www.example.com"
        get "#{https_host}#{sns_login_open_id_connect_path(id: auth.filename)}"
        auth_url = response.location
        state = Rack::Utils.parse_query(URI(auth_url).query)["state"]
        header = set_cookie_header_of(binding_cookie_name(state))
        expect(header).to be_present
        expect(header).to match(/httponly/i)
        expect(header).to match(/samesite=lax/i)
        expect(header).to match(/secure/i)

        get auth_url
        params = Rack::Utils.parse_query(URI(response.location).query)
        post "#{https_host}#{sns_login_open_id_connect_callback_path(id: auth.filename)}", params: params
        expect(response.status).to eq 303
        get "#{https_host}#{URI(response.location).request_uri}"
        expect(response.status).to eq 302
      end
    end
  end
end
