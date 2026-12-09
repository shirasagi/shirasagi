require 'spec_helper'

# SAML のログインが、init を実行したブラウザでだけ完了することを確認する。
#
# ログインは 2 段階で完了する。
#   1. POST consume: IdP からのクロスサイトの POST。SAML の応答を検証し、GET finish へリダイレクトする（Cookie は照合しない）
#   2. GET finish: init で保存した Cookie の秘密値を照合し、一致した場合だけログインさせる
#
# IdP が正規に発行した応答であっても、init を実行したブラウザ以外で完了しようとしたもの（ログイン CSRF で被害者のブラウザから
# 送らせた応答や、盗んだ応答を攻撃者のブラウザから送ったもの）は受け付けない。
describe "sns/login/saml#finish", type: :request, dbscope: :example do
  include_context "saml test idp"

  let(:filename) { unique_id }
  let(:user) { create :ss_user, uid: unique_id }

  def binding_cookie_name(state)
    "_ss_saml_#{state}"
  end

  def set_cookie_header_of(name)
    Array(response.headers["Set-Cookie"]).flat_map { |v| v.split("\n") }.find { |v| v.start_with?("#{name}=") }
  end

  # consume が finish へリダイレクトしたことを確認し、finish の URL を返す
  def expect_redirect_to_finish
    expect(response.status).to eq 303
    location = URI(response.location)
    expect(location.path).to eq "/.mypage/login/saml/#{filename}/finish"
    location.request_uri
  end

  context "when the login is completed in the browser which initiated it" do
    it do
      state, request_id = saml_init
      expect(cookies[binding_cookie_name(state)]).to be_present
      # トークンには秘密値そのものではなく、ダイジェストだけを保存する
      sso_token = SS::SSOToken.where(token: state).first
      expect(sso_token.browser_binding_digest).to be_present
      expect(sso_token.browser_binding_digest).not_to eq cookies[binding_cookie_name(state)]

      post_consume(valid_response(request_id), state)
      finish_url = expect_redirect_to_finish
      # consume の時点ではまだログインしていない
      expect(logged_in?).to be_falsey

      get finish_url
      expect(response.status).to eq 302
      # 使い終わった Cookie は削除される
      expect(cookies[binding_cookie_name(state)]).to be_blank
      expect(logged_in?).to be_truthy
    end
  end

  # IdP からのクロスサイトの POST には SameSite=Lax の Cookie が付かない。また、Chromium では SameSite 属性のない Cookie も、
  # 作成から 2 分を過ぎるとクロスサイトの POST に付かない。consume が Cookie に頼らずに成功し、IdP での認証に時間が
  # かかっても、トップレベルの GET 遷移である finish でログインを完了できることを確認する。
  context "when the cookie is not sent with the cross-site POST from the IdP" do
    it do
      state, request_id = saml_init
      secret = cookies[binding_cookie_name(state)]

      # IdP での認証に 5 分かかったとする（トークンの有効期限は 10 分）
      Timecop.travel(5.minutes.from_now) do
        # クロスサイトの POST には Cookie が付かない
        cookies.delete(binding_cookie_name(state))
        post_consume(valid_response(request_id), state)
        finish_url = expect_redirect_to_finish

        # finish へのトップレベルの GET 遷移には、SameSite=Lax の Cookie が付く
        cookies[binding_cookie_name(state)] = secret
        get finish_url
        expect(response.status).to eq 302
        expect(logged_in?).to be_truthy
      end
    end
  end

  context "when a victim's browser is made to post a response the attacker obtained (login CSRF)" do
    it do
      # 攻撃者が自分のブラウザで init し、自分の IdP アカウントで認証して正規の応答を得たとする
      state, request_id = saml_init
      xml = valid_response(request_id)

      # 被害者のブラウザ（Cookie を持たない）から送らせる
      reset!
      post_consume(xml, state)
      finish_url = expect_redirect_to_finish
      get finish_url
      expect(response.status).to eq 200
      expect(logged_in?).to be_falsey
      # 照合に失敗したトークンも再利用できない
      expect(SS::SSOToken.where(token: state).count).to eq 0
      expect(SS::SSOToken.count).to eq 0
    end
  end

  context "when a victim's browser is made to open the finish URL the attacker obtained (login CSRF)" do
    it do
      # 攻撃者が自分のブラウザで consume まで済ませ、finish の URL を得たとする
      state, request_id = saml_init
      post_consume(valid_response(request_id), state)
      finish_url = expect_redirect_to_finish

      # 被害者のブラウザ（Cookie を持たない）で開かせる
      reset!
      get finish_url
      expect(response.status).to eq 200
      expect(logged_in?).to be_falsey
    end
  end

  context "when the browser has a cookie whose secret does not match" do
    it do
      state, request_id = saml_init
      cookies[binding_cookie_name(state)] = SecureRandom.urlsafe_base64(32)

      post_consume(valid_response(request_id), state)
      get expect_redirect_to_finish
      expect(response.status).to eq 200
      expect(logged_in?).to be_falsey
    end
  end

  context "when the browser has a cookie of another token" do
    it do
      # 被害者のブラウザが、自分で init して得た Cookie を持っていても、攻撃者のトークンには使えない
      victim_state, _victim_request_id = saml_init
      victim_secret = cookies[binding_cookie_name(victim_state)]

      reset!
      state, request_id = saml_init
      xml = valid_response(request_id)

      reset!
      cookies[binding_cookie_name(victim_state)] = victim_secret
      post_consume(xml, state)
      get expect_redirect_to_finish
      expect(response.status).to eq 200
      expect(logged_in?).to be_falsey
    end
  end

  context "when the finish URL is opened twice" do
    it do
      state, request_id = saml_init
      secret = cookies[binding_cookie_name(state)]
      post_consume(valid_response(request_id), state)
      finish_url = expect_redirect_to_finish
      get finish_url
      expect(response.status).to eq 302

      # 攻撃者が finish の URL と Cookie を盗んで、別のブラウザから開いたとする
      reset!
      cookies[binding_cookie_name(state)] = secret
      get finish_url
      expect(response.status).to eq 404
      expect(logged_in?).to be_falsey
    end
  end

  context "when the RelayState of init is used as the handle of finish" do
    it do
      # consume で応答の検証に成功していないトークンでは、ログインを完了できない
      state, _request_id = saml_init
      get "/.mypage/login/saml/#{filename}/finish", params: { handle: state }
      expect(response.status).to eq 404
      expect(logged_in?).to be_falsey
    end
  end

  context "when the handle of finish is used as RelayState of consume" do
    it do
      state, request_id = saml_init
      post_consume(valid_response(request_id), state)
      handle = Rack::Utils.parse_query(URI(expect_redirect_to_finish).query)["handle"]

      # finish を待つトークンには AuthnRequest の ID がないため、consume では使えない
      _another_state, another_request_id = saml_init
      post_consume(valid_response(another_request_id), handle)
      expect(response.status).to eq 404
      expect(logged_in?).to be_falsey
    end
  end

  context "when the user is locked between consume and finish" do
    it do
      state, request_id = saml_init
      post_consume(valid_response(request_id), state)
      finish_url = expect_redirect_to_finish

      user.set(lock_state: "locked")
      get finish_url
      expect(response.status).to eq 200
      expect(logged_in?).to be_falsey
    end
  end

  context "cookie attributes" do
    context "with http" do
      it do
        state, _request_id = saml_init
        header = set_cookie_header_of(binding_cookie_name(state))
        expect(header).to be_present
        expect(header).to match(/path=\/\.mypage\/login\/saml\/#{filename}(;|$)/i)
        expect(header).to match(/httponly/i)
        # finish へのトップレベルの GET 遷移で送られれば十分なので、SameSite=Lax でよい（SameSite=None は要らない）
        expect(header).to match(/samesite=lax/i)
        expect(header).not_to match(/secure/i)
      end
    end

    context "with https" do
      let(:host) { "https://www.example.com" }

      it do
        state, request_id = saml_init("#{host}#{sns_login_saml_path(id: filename)}")
        header = set_cookie_header_of(binding_cookie_name(state))
        expect(header).to be_present
        expect(header).to match(/httponly/i)
        expect(header).to match(/samesite=lax/i)
        expect(header).to match(/secure/i)

        post_consume(valid_response(request_id), state, origin: host)
        expect(response.status).to eq 303
        get "#{host}#{URI(response.location).request_uri}"
        expect(response.status).to eq 302
      end
    end
  end
end
