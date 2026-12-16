require 'spec_helper'

# OpenID Connect の state が、発行した設定と init を実行したブラウザ（セッション）に紐付いていることを確認する。
describe "sns/login/open_id_connect#callback", type: :request, dbscope: :example do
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

  # init から IdP（モック）を経て、コールバックの URL（id_token と state を含む）を得る
  def callback_url(item = auth)
    get sns_login_open_id_connect_path(id: item.filename)
    expect(response.status).to eq 302

    get response.location
    expect(response.status).to eq 302
    response.location
  end

  def logged_in?
    get sns_mypage_path
    response.status == 200
  end

  it "records the setting and the browser binding on the state" do
    url = callback_url
    state = Rack::Utils.parse_query(URI(url).query)["state"]
    sso_token = SS::SSOToken.find_by(token: state)
    expect(sso_token.auth_setting_type).to eq auth.class.name
    expect(sso_token.auth_setting_id).to eq auth.id
    expect(sso_token.browser_binding_digest).to be_present
  end

  context "when the callback is sent from another browser" do
    it do
      # 攻撃者のブラウザで得たコールバックを、被害者のブラウザ（自分でも init 済み）で開かせる
      url = callback_url
      reset!
      callback_url

      get url
      expect(response.status).to eq 403
      expect(logged_in?).to be_falsey
    end
  end

  context "when the state was issued by another setting" do
    it do
      # auth2 で init して得た state を、auth のコールバックに送る
      url = callback_url(auth2)
      query = Rack::Utils.parse_query(URI(url).query)

      get sns_login_open_id_connect_callback_path(id: auth.filename), params: query
      expect(response.status).to eq 403
      expect(logged_in?).to be_falsey
      # state は消費済みなので、本来の設定でも使えない
      expect(SS::SSOToken.where(token: query["state"]).count).to eq 0
    end
  end
end
