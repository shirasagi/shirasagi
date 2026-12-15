require 'spec_helper'

describe "sys_db", type: :feature, dbscope: :example do
  let(:index_path) { sys_db_colls_path }

  context "when db tool is disabled (default)" do
    it "without auth" do
      visit index_path
      expect(status_code).to eq 404
    end

    it "with auth" do
      login_sys_user
      visit index_path
      expect(status_code).to eq 404

      visit sys_db_docs_path(coll: SS::User.collection_name.to_s)
      expect(status_code).to eq 404
    end
  end

  context "when db tool is enabled" do
    before do
      @save_db_tool = SS.config.replace_value_at(:ss, :db_tool, { "disable" => false })
    end

    after do
      SS.config.replace_value_at(:ss, :db_tool, @save_db_tool)
    end

    it "without auth" do
      visit index_path
      expect(status_code).to eq 200
      expect(page).to have_css(".login-box", text: I18n.t("ss.login"))
    end

    context "with auth" do
      before do
        # use_sys_db_tool は起動時に DB ツールが有効な場合のみ登録されるため、テストでは明示的に付与する
        sys_role.add_to_set(permissions: %w(use_sys_db_tool))
        login_sys_user
      end

      it "#index" do
        visit index_path
        expect(status_code).to eq 200
        expect(current_path).not_to eq sns_login_path

        within ".index" do
          click_on SS::Sequence.collection_name
        end
        within ".index" do
          within first("tbody tr") do
            click_on I18n.t("ss.links.show")
          end
        end
      end
    end

    context "with user who lacks use_sys_db_tool" do
      let(:role) { create(:sys_role, name: unique_id, permissions: Sys::Role.permission_names - %w(use_sys_db_tool)) }
      let(:user) { create(:sys_user, uid: unique_id, email: "#{unique_id}@example.jp", sys_role_ids: [ role.id ]) }

      before { login_user(user) }

      it do
        visit index_path
        expect(status_code).to eq 403

        visit sys_db_docs_path(coll: SS::User.collection_name.to_s)
        expect(status_code).to eq 403

        visit sys_db_doc_path(coll: SS::User.collection_name.to_s, id: user.id)
        expect(status_code).to eq 403
      end
    end
  end
end
