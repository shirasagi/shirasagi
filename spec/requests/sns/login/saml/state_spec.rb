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
