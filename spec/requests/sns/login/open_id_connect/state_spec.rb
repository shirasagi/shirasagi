require 'spec_helper'

# 無効（state: disabled）にした OpenID Connect 設定では、ログインを開始・完了できないことを確認する。
#
# ログイン画面には有効な設定だけが表示されるが、init などの URL を直接開いた場合も同じように拒否する。
describe "sns/login/open_id_connect", type: :request, dbscope: :example do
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

  # callback が finish へリダイレクトしたことを確認し、finish の URL を返す
  def expect_redirect_to_finish
    expect(response.status).to eq 303
    URI(response.location).request_uri
  end

  context "when the setting is enabled" do
    it do
      get callback_url
      get expect_redirect_to_finish
      expect(response.status).to eq 302
      expect(logged_in?).to be_truthy
    end
  end

  context "when the setting is disabled" do
    it "#init" do
      auth.update!(state: "disabled")

      get sns_login_open_id_connect_path(id: auth.filename)
      expect(response.status).to eq 404
      expect(SS::SSOToken.count).to eq 0
    end
  end

  context "when the setting is disabled after init" do
    it "#callback" do
      url = callback_url
      auth.update!(state: "disabled")

      get url
      expect(response.status).to eq 404
      expect(logged_in?).to be_falsey
    end
  end

  context "when the setting is disabled after callback" do
    it "#finish" do
      get callback_url
      finish_url = expect_redirect_to_finish
      auth.update!(state: "disabled")

      get finish_url
      expect(response.status).to eq 404
      expect(logged_in?).to be_falsey
    end
  end
end
