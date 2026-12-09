require 'spec_helper'

# 環境変数によるログイン（Sys::Auth::Environment）を確認する。
#
# 無効（state: disabled）にした設定では、ログイン画面に表示されない URL を直接開いても、ログインできないことを確認する。
describe "sns/login/environment#login", type: :request, dbscope: :example do
  # 環境変数として、リクエストヘッダー（X-Remote-User → HTTP_X_REMOTE_USER）を使う設定とする。
  # 本来はリバースプロキシなどが設定する値で、利用者が送ったヘッダーは取り除かれる前提で使われる。
  let(:key) { "HTTP_X_REMOTE_USER" }
  let!(:auth) do
    Sys::Auth::Environment.create!(name: unique_id, filename: unique_id, keys: [ key ])
  end

  def logged_in?
    get sns_mypage_path
    response.status == 200
  end

  context "when the setting is enabled" do
    it do
      get sns_login_env_path(id: auth.filename), headers: { "X-Remote-User" => sys_user.email }
      expect(response.status).to eq 302
      expect(logged_in?).to be_truthy
    end
  end

  context "when the setting is disabled" do
    before { auth.update!(state: "disabled") }

    it do
      get sns_login_env_path(id: auth.filename), headers: { "X-Remote-User" => sys_user.email }
      expect(response.status).to eq 404
      expect(logged_in?).to be_falsey
    end
  end

  context "when the setting does not exist" do
    it do
      get sns_login_env_path(id: unique_id), headers: { "X-Remote-User" => sys_user.email }
      expect(response.status).to eq 404
      expect(logged_in?).to be_falsey
    end
  end
end
