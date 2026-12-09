require 'spec_helper'

# OpenID Connect のコールバックが、同じ state を 1 回だけ受け付けることを確認する。
describe "sns/login/open_id_connect#callback", type: :request, dbscope: :example do
  let(:host) { "www.example.com" }
  let!(:auth) do
    Sys::Auth::OpenIdConnect.create!(
      name: unique_id, filename: unique_id, text: sys_user.email,
      client_id: unique_id, in_client_secret: unique_id,
      issuer: "http://#{unique_id}.example.jp", response_type: "id_token"
    )
  end

  before do
    auth.auth_url = sns_login_open_id_connect_implicit_url(protocol: "http", host: host, id: auth.filename)
    auth.save!
  end

  # init から IdP（モック）を経て、コールバックの URL（id_token と state を含む）を得る
  def callback_url
    get sns_login_open_id_connect_path(id: auth.filename)
    expect(response.status).to eq 302

    get response.location
    expect(response.status).to eq 302
    response.location
  end

  def logged_in?
    get sns_mypage_path
    response.status == 200
  end

  it do
    url = callback_url
    state = Rack::Utils.parse_query(URI(url).query)["state"]
    expect(SS::SSOToken.where(token: state).count).to eq 1

    get url
    expect(response.status).to eq 302
    expect(logged_in?).to be_truthy
    # コールバックで SSO トークンは削除される
    expect(SS::SSOToken.where(token: state).count).to eq 0

    # 別のセッションで、取得したコールバックをそのまま再送（リプレイ）しても受け付けない
    reset!
    callback_url
    get url
    expect(response.status).to eq 403
    expect(logged_in?).to be_falsey
  end
end
