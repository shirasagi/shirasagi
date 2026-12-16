require 'spec_helper'

# OpenID Connect のコールバックが、同じ state を 1 回だけ受け付けることを確認する。
describe "sns/login/open_id_connect#callback", type: :request, dbscope: :example, keycloak: true do
  let(:filename) { unique_id }
  let(:client_id) { unique_id }
  let(:client_secret) { unique_id }
  let(:user) { create :ss_user, uid: unique_id }
  # request spec でシラサギへアクセスする URL のオリジン（rack-test の既定）
  let(:host) { "http://www.example.com" }
  let(:realm) do
    create_keycloak_oidc_realm(
      usernames: [user.email], client_id: client_id, client_secret: client_secret,
      redirect_uris: keycloak_oidc_redirect_uris(filename, host: host))
  end

  let(:response_mode) { nil }

  before do
    create_keycloak_oidc_auth(
      realm: realm, filename: filename, client_id: client_id, client_secret: client_secret, response_type: response_type,
      response_mode: response_mode)
  end

  # init を呼び、Keycloak へログインして、コールバックへ送られる値（id_token または code と、state）を得る
  def callback_params
    get sns_login_open_id_connect_path(id: filename)
    expect(response.status).to eq 302

    callback = keycloak_oidc_callback(response.location, user.email)
    expect(callback[:method]).to eq(response_mode == "form_post" ? :post : :get)
    callback[:params]
  end

  # Keycloak と同じ方法（GET または POST）でコールバックへ送る
  def send_callback(params)
    path = sns_login_open_id_connect_callback_path(id: filename)
    response_mode == "form_post" ? post(path, params: params) : get(path, params: params)
  end

  def logged_in?
    get sns_mypage_path
    response.status == 200
  end

  shared_examples "the callback accepts the state only once" do
    it do
      params = callback_params
      expect(SS::SSOToken.where(token: params["state"]).count).to eq 1

      send_callback(params)
      # ログインは、リダイレクト先の finish（init を実行したブラウザかどうかを照合する）で完了する
      expect(response.status).to eq 303
      follow_redirect!
      expect(response.status).to eq 302
      expect(logged_in?).to be_truthy
      # コールバックで SSO トークンは削除される
      expect(SS::SSOToken.where(token: params["state"]).count).to eq 0

      # 別のセッションで、取得したコールバックをそのまま再送（リプレイ）しても受け付けない
      reset!
      callback_params
      send_callback(params)
      expect(response.status).to eq 403
      expect(logged_in?).to be_falsey
    end
  end

  context "with implicit flow" do
    let(:response_type) { "id_token" }

    it_behaves_like "the callback accepts the state only once"

    context "when response_mode is form_post" do
      let(:response_mode) { "form_post" }

      it_behaves_like "the callback accepts the state only once"
    end
  end

  context "with authorization code flow" do
    let(:response_type) { "code" }

    it_behaves_like "the callback accepts the state only once"

    context "when response_mode is form_post" do
      let(:response_mode) { "form_post" }

      it_behaves_like "the callback accepts the state only once"
    end
  end
end
