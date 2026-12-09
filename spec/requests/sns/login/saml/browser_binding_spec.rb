require 'spec_helper'

# SAML の RelayState（SSOToken）が、init を実行したブラウザに紐付いていることを確認する。
#
# IdP が正規に発行した応答であっても、init を実行したブラウザ以外から送られたもの（ログイン CSRF で被害者のブラウザから
# 送らせた応答や、盗んだ応答を攻撃者のブラウザから送ったもの）は受け付けない。
describe "sns/login/saml#consume", type: :request, dbscope: :example do
  include_context "saml test idp"

  let(:filename) { unique_id }
  let(:user) { create :ss_user, uid: unique_id }

  def binding_cookie_name(state)
    "_ss_saml_#{state}"
  end

  def set_cookie_header_of(name)
    Array(response.headers["Set-Cookie"]).flat_map { |v| v.split("\n") }.find { |v| v.start_with?("#{name}=") }
  end

  context "when the response is posted from the browser which initiated the login" do
    it do
      state, request_id = saml_init
      expect(cookies[binding_cookie_name(state)]).to be_present
      # トークンには秘密値そのものではなく、ダイジェストだけを保存する
      sso_token = SS::SSOToken.where(token: state).first
      expect(sso_token.browser_binding_digest).to be_present
      expect(sso_token.browser_binding_digest).not_to eq cookies[binding_cookie_name(state)]

      post_consume(valid_response(request_id), state)
      expect(response.status).to eq 302
      # 使い終わった Cookie は削除される
      expect(cookies[binding_cookie_name(state)]).to be_blank
      expect(logged_in?).to be_truthy
    end
  end

  context "when the response is posted from another browser (login CSRF)" do
    it do
      # 攻撃者が自分のブラウザで init し、自分の IdP アカウントで認証して正規の応答を得たとする
      state, request_id = saml_init
      xml = valid_response(request_id)

      # 被害者のブラウザ（Cookie を持たない）から送らせる
      reset!
      post_consume(xml, state)
      expect(response.status).to eq 200
      expect(logged_in?).to be_falsey
      # 照合に失敗したトークンも再利用できない
      expect(SS::SSOToken.where(token: state).count).to eq 0
    end
  end

  context "when the browser has a cookie whose secret does not match" do
    it do
      state, request_id = saml_init
      cookies[binding_cookie_name(state)] = SecureRandom.urlsafe_base64(32)

      post_consume(valid_response(request_id), state)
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
        # http では SameSite=None を付けられない（Secure が必須）ため、SameSite 属性を付けない
        expect(header).not_to match(/samesite/i)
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
        # IdP からのクロスサイトの POST でも送られるように SameSite=None; Secure を付ける
        expect(header).to match(/samesite=none/i)
        expect(header).to match(/secure/i)

        post_consume(valid_response(request_id), state, origin: host)
        expect(response.status).to eq 302
      end
    end
  end
end
