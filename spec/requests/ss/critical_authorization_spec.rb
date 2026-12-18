require 'spec_helper'

# 権限チェックの欠落などにより、一般ユーザー・匿名ユーザーが重大な操作を行えてしまう問題の回帰テスト
describe "critical authorization", type: :request, dbscope: :example do
  def login(user)
    get sns_auth_token_path(format: :json)
    expect(response.status).to eq 200
    @auth_token = response.parsed_body["auth_token"]

    params = { 'authenticity_token' => @auth_token, 'item[email]' => user.email, 'item[password]' => ss_pass }
    post sns_login_path(format: :json), params: params
    expect(response.status).to eq 204
  end

  def csv_upload(csv)
    Rack::Test::UploadedFile.new(StringIO.new(csv), "text/csv", original_filename: "#{unique_id}.csv")
  end

  context "cms" do
    let!(:site) { cms_site }
    let!(:admin) { cms_user }
    let!(:user) { create :cms_test_user, group_ids: admin.group_ids }

    before { login(user) }

    context "site deletion" do
      it do
        delete cms_site_path(site: site, format: :json), params: { authenticity_token: @auth_token }
        expect(response.status).to eq 404
        delete cms_generate_lock_path(site: site, format: :json), params: { authenticity_token: @auth_token }
        expect(response.status).to eq 404
        post cms_site_path(site: site, format: :json), params: { authenticity_token: @auth_token, item: { name: unique_id } }
        expect(response.status).to eq 404

        expect(Cms::Site.where(id: site.id)).to be_present
      end
    end

    context "user import" do
      let(:csv) { Cms::User.unscoped.where(id: admin.id).to_csv(site: site) }

      it do
        get import_cms_users_path(site: site)
        expect(response.status).to eq 403

        post import_cms_users_path(site: site), params: { authenticity_token: @auth_token, item: { in_file: csv_upload(csv) } }
        expect(response.status).to eq 403

        get download_cms_users_path(site: site)
        expect(response.status).to eq 403
      end
    end

    context "role import" do
      it do
        post import_cms_roles_path(site: site),
params: { authenticity_token: @auth_token, item: { file: csv_upload("id,name\n") } }
        expect(response.status).to eq 403

        get download_cms_roles_path(site: site)
        expect(response.status).to eq 403
      end
    end

    context "oauth2 application registration" do
      it do
        params = {
          authenticity_token: @auth_token, type: "service",
          item: { name: unique_id, client_id: unique_id, state: "enabled", permissions: %w(edit_sys_users) }
        }
        expect do
          post sys_auth_oauth2_applications_path, params: params
        end.not_to(change { SS::OAuth2::Application::Base.count })
        expect(response.status).to eq 403
      end
    end

    context "webmail role import" do
      it do
        post import_webmail_roles_path, params: { authenticity_token: @auth_token, item: { in_file: csv_upload("id,name\n") } }
        expect(response.status).to eq 403

        get download_webmail_roles_path
        expect(response.status).to eq 403
      end
    end

    context "large file upload with string blob" do
      let(:file_id) { SecureRandom.uuid }
      let(:target) { "#{Rails.root}/Gemfile" }
      let!(:max_filesize) { create :ss_max_file_size, in_size_mb: 1 }

      it do
        user.cms_role_ids = admin.cms_role_ids
        user.save!

        init_params = {
          authenticity_token: @auth_token, item: { files: [{ file_id: file_id, filename: "a.txt", size: File.size(target) }] }
        }
        post cms_apis_large_file_upload_initialize_path(site: site, format: :json), params: init_params
        expect(response.status).to eq 200
        expect(response.parsed_body["files"]).to have(1).items

        upload_params = { authenticity_token: @auth_token, item: { file_id: file_id, blob: target, part_no: 0 } }
        post cms_apis_large_file_upload_upload_path(site: site, format: :json), params: upload_params
        expect(response.status).to eq 400

        task = Cms::LargeFileUploadTask.all.first
        expect(Dir.glob("#{task.base_dir}/part_*")).to be_blank
      end
    end
  end

  context "cms user import limited to site users" do
    let!(:site) { cms_site }
    let!(:admin) { cms_user }
    let!(:other_group) { create :cms_group, name: "other-#{unique_id}" }
    let!(:other_user) { create :cms_test_user, group_ids: [ other_group.id ] }
    let(:csv) { Cms::User.unscoped.where(id: other_user.id).to_csv(site: site).sub(other_user.name, "changed") }

    it do
      item = Cms::User.new(cur_site: site, in_file: csv_upload(csv))
      item.import
      expect(item.errors).to be_present
      expect(Cms::User.find(other_user.id).name).to eq other_user.name
    end
  end

  context "gws" do
    let!(:site) { gws_site }
    let!(:admin) { gws_user }
    let!(:user) { create :gws_user, group_ids: admin.group_ids }

    before { login(user) }

    it do
      delete gws_site_path(site: site, format: :json), params: { authenticity_token: @auth_token }
      expect(response.status).to eq 404
      expect(Gws::Group.where(id: site.id)).to be_present

      post import_gws_users_path(site: site), params: { authenticity_token: @auth_token, item: { in_file: csv_upload("id\n") } }
      expect(response.status).to eq 403
      post webmail_import_gws_users_path(site: site),
params: { authenticity_token: @auth_token, item: { in_file: csv_upload("id\n") } }
      expect(response.status).to eq 403
      get download_all_gws_users_path(site: site)
      expect(response.status).to eq 403

      post import_gws_roles_path(site: site), params: { authenticity_token: @auth_token, item: { in_file: csv_upload("id\n") } }
      expect(response.status).to eq 403
    end
  end

  context "anonymous board post with file_ids" do
    let!(:site) { cms_site }
    let!(:layout) { create_cms_layout }
    let!(:node) { create :board_node_post, cur_site: site, layout_id: layout.id, deny_url: 'allow', captcha: 'disabled' }
    let!(:private_file) { tmp_ss_file(contents: "#{Rails.root}/spec/fixtures/ss/logo.png", user: cms_user) }

    it do
      params = {
        item: {
          name: unique_id, text: unique_id, poster: unique_id, email: "#{unique_id}@example.jp",
          delete_key: "1234", file_ids: [ private_file.id ]
        }
      }
      post "#{node.full_url}create", params: params

      post = Board::Post.site(site).where(node_id: node.id).first
      expect(post).to be_present
      expect(post.file_ids).to be_blank
      expect(SS::File.where(id: private_file.id).first.owner_item_id).to be_blank
    end
  end

  context "page creation with master_id" do
    let!(:site) { cms_site }
    let!(:node) { create :article_node_page, cur_site: site }
    let!(:victim) { create :article_page, cur_site: site, cur_node: node, name: "victim", state: "public" }

    before { login(cms_user) }

    it do
      params = {
        authenticity_token: @auth_token,
        item: { name: "attacker", basename: "attacker", master_id: victim.id, state: "public" }
      }
      post article_pages_path(site: site, cid: node, format: :json), params: params

      expect(Article::Page.find(victim.id).name).to eq "victim"
      created = Article::Page.site(site).where(name: "attacker").first
      expect(created.master_id).to be_blank if created
    end
  end

  context "node copy" do
    let!(:site) { cms_site }
    let!(:admin) { cms_user }
    let!(:node) { create :uploader_node_file, cur_site: site }
    let(:traversal_filename) { "a\n../../../../tmp/#{unique_id}" }

    context "without edit permission" do
      let!(:user) { create :cms_test_user, group_ids: admin.group_ids }

      before { login(user) }

      it do
        get node_copy_path(site: site, cid: node)
        expect(response.status).to eq 403

        params = {
          authenticity_token: @auth_token,
          item: { target_node_name: unique_id, target_node_filename: unique_id }
        }
        post node_copy_path(site: site, cid: node, format: :json), params: params
        expect(response.status).to eq 403
        expect(Cms::CopyNodesTask.where(node_id: node.id).first.try(:target_node_filename)).to be_blank
      end
    end

    context "with multiline target filename" do
      before { login(admin) }

      it do
        params = {
          authenticity_token: @auth_token,
          item: { target_node_name: unique_id, target_node_filename: traversal_filename }
        }
        post node_copy_path(site: site, cid: node, format: :json), params: params
        expect(response.status).to eq 422
        expect(Cms::CopyNodesTask.where(node_id: node.id).first.try(:target_node_filename)).to be_blank
      end
    end

    context "content filename validation" do
      it do
        item = build :cms_node, cur_site: site, filename: traversal_filename
        expect(item).to be_invalid
        expect(item.errors[:filename]).to be_present

        item = build :cms_node, cur_site: site, basename: traversal_filename
        expect(item).to be_invalid
        expect(item.errors[:basename]).to be_present
      end
    end
  end

  context "uploader" do
    let!(:site) { cms_site }
    let!(:admin) { cms_user }
    let!(:node) { create :uploader_node_file, cur_site: site, filename: "upl#{unique_id}" }
    let!(:sibling) { create :uploader_node_file, cur_site: site, filename: "#{node.filename}2" }
    let(:base_path) { "/.s#{site.id}/uploader#{node.id}/files/#{node.filename}" }
    let(:logo) { "#{Rails.root}/spec/fixtures/ss/logo.png" }

    before do
      Fs.mkdir_p(node.path)
      Fs.binwrite("#{node.path}/logo.png", File.binread(logo))
    end

    after do
      Fs.rm_rf(node.path)
      Fs.rm_rf(sibling.path)
    end

    context "without edit permission" do
      let!(:user) { create :cms_test_user, group_ids: admin.group_ids }

      before { login(user) }

      it do
        post "#{base_path}?format=json", params: { authenticity_token: @auth_token, item: { directory: "dir1" } }
        expect(response.status).to eq 403
        expect(Fs.exist?("#{node.path}/dir1")).to be_falsey

        files = [ Rack::Test::UploadedFile.new(logo, "image/png", true, original_filename: "x.png") ]
        post "#{base_path}?format=json", params: { authenticity_token: @auth_token, item: { files: files } }
        expect(response.status).to eq 403
        expect(Fs.exist?("#{node.path}/x.png")).to be_falsey
      end
    end

    context "with edit permission" do
      before { login(admin) }

      it "rejects multiline directory names" do
        post "#{base_path}?format=json", params: { authenticity_token: @auth_token, item: { directory: "a\nb.rb\n.." } }
        expect(response.status).to eq 422
        expect(Fs.glob("#{node.path}/*").map { |f| ::File.basename(f) }).to eq %w(logo.png)
      end

      it "rejects renaming outside of the node" do
        outside = "#{node.filename}/a\n../../../../tmp/#{unique_id}.png"
        put "#{base_path}/logo.png?format=json", params: { authenticity_token: @auth_token, item: { filename: outside } }
        expect(response.status).to eq 400
        expect(Fs.exist?("#{node.path}/logo.png")).to be_truthy
      end

      it "rejects renaming into a sibling node sharing the prefix" do
        put "#{base_path}/logo.png?format=json", params: {
          authenticity_token: @auth_token, item: { filename: "#{sibling.filename}/logo.png" }
        }
        expect(response.status).to eq 400
        expect(Fs.exist?("#{node.path}/logo.png")).to be_truthy
        expect(Fs.exist?("#{sibling.path}/logo.png")).to be_falsey
      end
    end

    context "filename validation" do
      it do
        item = Uploader::File.new(path: "#{node.path}/a\nb.rb\n..", is_dir: true, site: site)
        expect(item).to be_invalid

        item = Uploader::File.new(path: "#{node.path}/a\nb.rb\n../x.png", binary: "x", site: site)
        expect(item).to be_invalid
      end
    end
  end
end
