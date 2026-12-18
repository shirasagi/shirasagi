require 'spec_helper'

# フォームプレビューで、送信された _type により任意のクラスを生成・保存できないことの回帰テスト
describe "cms form preview column values", type: :request, dbscope: :example do
  let!(:site) { cms_site }
  let!(:user) { create :cms_test_user, group_ids: cms_user.group_ids }
  let!(:node) { create :article_node_page, cur_site: site }
  let!(:form) { create(:cms_form, cur_site: site, state: 'public', sub_type: 'static') }
  let!(:column1) { create(:cms_column_text_field, cur_site: site, cur_form: form, order: 1, input_type: 'text') }
  let(:value) { unique_id }
  let!(:item) do
    create(
      :article_page, cur_site: site, cur_node: node, form: form,
      column_values: [ column1.value_type.new(column: column1, value: value) ]
    )
  end
  let(:form_preview_path) { cms_form_preview_path(site: site.id, path: "#{node.filename}/#{item.basename}") }

  before do
    get sns_auth_token_path(format: :json)
    @auth_token = response.parsed_body["auth_token"]

    params = { 'authenticity_token' => @auth_token, 'item[email]' => user.email, 'item[password]' => ss_pass }
    post sns_login_path(format: :json), params: params
    expect(response.status).to eq 204
  end

  context "with non column value type" do
    let(:client_id) { unique_id }
    let(:public_key) { OpenSSL::PKey::RSA.generate(2048).public_key.to_pem }

    it do
      params = {
        authenticity_token: @auth_token,
        preview_item: {
          id: item.id, route: item.route,
          column_values: [
            {
              _type: "SS::OAuth2::Application::Service", name: unique_id, client_id: client_id,
              state: "enabled", permissions: %w(edit_sys_users), public_key_type: "rsa", in_public_key: public_key
            }
          ]
        }
      }
      post form_preview_path, params: params
      expect(response.status).to eq 400

      expect(SS::OAuth2::Application::Base.where(client_id: client_id)).to be_blank
    end
  end

  context "with column value type" do
    let(:preview_value) { unique_id }

    it do
      params = {
        authenticity_token: @auth_token,
        preview_item: {
          id: item.id, route: item.route,
          column_values: [
            { _type: column1.value_type.name, column_id: column1.id, order: 0, value: preview_value }
          ]
        }
      }
      post form_preview_path, params: params
      expect(response.status).to eq 200
      expect(response.body).to include(preview_value)

      # プレビューしただけでページの内容が変わらないこと
      item.reload
      expect(item.column_values.map(&:value)).to eq [ value ]
    end
  end
end
