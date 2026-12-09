require 'spec_helper'

# 無効（state: disabled）にした SAML 設定では、ログインを開始・完了できないことを確認する。
#
# ログイン画面には有効な設定だけが表示されるが、init などの URL を直接開いた場合も同じように拒否する。
# メタデータは、無効にしている間に IdP 側の設定を作業できるよう、引き続き取得できる。
describe "sns/login/saml", type: :request, dbscope: :example do
  include_context "saml test idp"

  let(:filename) { unique_id }
  let(:user) { create :ss_user, uid: unique_id }
  let(:item) { Sys::Auth::Saml.find_by(filename: filename) }

  context "when the saml setting is disabled" do
    before { item.update!(state: "disabled") }

    it "#init" do
      get sns_login_saml_path(id: filename)
      expect(response.status).to eq 404
      expect(SS::SSOToken.count).to eq 0
    end

    it "#metadata" do
      get sns_login_saml_metadata_path(id: filename)
      expect(response.status).to eq 200
      expect(response.body).to include(sp_entity_id)
    end
  end

  context "when the saml setting is disabled after init" do
    it "#consume" do
      state, request_id = saml_init
      item.update!(state: "disabled")

      post_consume(valid_response(request_id), state)
      expect(response.status).to eq 404
      expect(logged_in?).to be_falsey
    end
  end

  context "when the saml setting is disabled after consume" do
    it "#finish" do
      state, request_id = saml_init
      post_consume(valid_response(request_id), state)
      expect(response.status).to eq 303
      finish_url = URI(response.location).request_uri
      item.update!(state: "disabled")

      get finish_url
      expect(response.status).to eq 404
      expect(logged_in?).to be_falsey
    end
  end

  # A で始めたログインを、A を無効にした後に、同じ IdP を使う別の有効な設定 B で完了させようとしても、受け付けない。
  context "when the login started with a disabled setting is completed with another enabled setting" do
    let(:other_filename) { unique_id }

    before do
      Sys::Auth::Saml.create!(
        name: unique_id, filename: other_filename, entity_id: idp_entity_id, sso_url: "https://idp.example.jp/sso",
        name_id_format: "urn:oasis:names:tc:SAML:1.1:nameid-format:unspecified",
        x509_cert: SS::Crypto.encrypt(idp_cert.to_pem))
    end

    # A の init で発行された RelayState を、B 宛ての応答と一緒に B の consume へ送る
    it "#consume" do
      state, request_id = saml_init
      item.update!(state: "disabled")

      post_consume(valid_response(request_id, sp_filename: other_filename), state, sp_filename: other_filename)
      expect(response.status).to eq 404
      expect(logged_in?).to be_falsey
      expect(SS::SSOToken.where(token: state).count).to eq 0
    end

    # A の consume で作られた handle を、B の finish へ渡す。
    # ブラウザに紐付ける Cookie は A のパスに保存されるが、利用者は自分のブラウザの Cookie を B のパスへ複製できる。
    it "#finish" do
      state, request_id = saml_init
      post_consume(valid_response(request_id), state)
      expect(response.status).to eq 303
      handle = Rack::Utils.parse_query(URI(response.location).query)["handle"]
      item.update!(state: "disabled")

      cookie_name = "#{Sns::Login::SamlController::BROWSER_BINDING_COOKIE_PREFIX}#{state}"
      cookie = cookies.get_cookie(cookie_name)
      expect(cookie).to be_present
      cookies[cookie_name] = cookie.value

      get sns_login_saml_finish_path(id: other_filename, handle: handle)
      expect(response.status).to eq 404
      expect(logged_in?).to be_falsey
      expect(SS::SSOToken.where(token: handle).count).to eq 0
    end
  end

  context "when the saml setting is enabled" do
    it do
      state, request_id = saml_init
      post_consume(valid_response(request_id), state)
      expect(response.status).to eq 303
      follow_redirect!
      expect(response.status).to eq 302
      expect(logged_in?).to be_truthy
    end
  end
end
