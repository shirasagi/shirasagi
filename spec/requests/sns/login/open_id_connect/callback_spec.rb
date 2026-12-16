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

  before do
    create_keycloak_oidc_auth(
      realm: realm, filename: filename, client_id: client_id, client_secret: client_secret, response_type: response_type)
  end

  # init を呼び、Keycloak へログインして、コールバックへ送られる値（id_token または code と、state）を得る
  def callback_params
    get sns_login_open_id_connect_path(id: filename)
    expect(response.status).to eq 302

    keycloak_oidc_callback(response.location, user.email)[:params]
  end

  def logged_in?
    get sns_mypage_path
    response.status == 200
  end

  shared_examples "the callback accepts the state only once" do
    it do
      params = callback_params
      expect(SS::SSOToken.where(token: params["state"]).count).to eq 1

      get sns_login_open_id_connect_callback_path(id: filename), params: params
      expect(response.status).to eq 302
      expect(logged_in?).to be_truthy
      # コールバックで SSO トークンは削除される
      expect(SS::SSOToken.where(token: params["state"]).count).to eq 0

      # 別のセッションで、取得したコールバックをそのまま再送（リプレイ）しても受け付けない
      reset!
      callback_params
      get sns_login_open_id_connect_callback_path(id: filename), params: params
      expect(response.status).to eq 403
      expect(logged_in?).to be_falsey
    end
  end

  context "with implicit flow" do
    let(:response_type) { "id_token" }

    it_behaves_like "the callback accepts the state only once"
  end

  context "with authorization code flow" do
    let(:response_type) { "code" }

    it_behaves_like "the callback accepts the state only once"
  end
end
