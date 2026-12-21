require 'spec_helper'

# サイト複製で、権限のないユーザーが実行できたり、複製先がサイト外を指したりしないことの回帰テスト
describe "sys site copy", type: :request, dbscope: :example do
  let!(:site) { cms_site }
  let(:params) do
    {
      authenticity_token: @auth_token,
      item: {
        target_host_name: unique_id, target_host_host: unique_id, target_host_domains: "#{unique_id}.example.jp",
        source_site_id: site.id, copy_contents: [""]
      }
    }
  end

  def login(user)
    get sns_auth_token_path(format: :json)
    expect(response.status).to eq 200
    @auth_token = response.parsed_body["auth_token"]

    login_params = { 'authenticity_token' => @auth_token, 'item[email]' => user.email, 'item[password]' => ss_pass }
    post sns_login_path(format: :json), params: login_params
    expect(response.status).to eq 204
  end

  context "without sys permission" do
    before { login(ss_user) }

    it do
      post sys_site_copy_confirm_path(format: :json), params: params
      expect(response.status).to eq 403

      post sys_site_copy_run_path(format: :json), params: params
      expect(response.status).to eq 403

      expect(Sys::SiteCopyTask.first.try(:target_host_host)).to be_blank
      expect(enqueued_jobs.size).to eq 0
    end
  end

  context "with traversal subdir" do
    before { login(sys_user) }

    it do
      ["../../../../tmp/#{unique_id}", "a/../../#{unique_id}", "a\n../#{unique_id}", "/#{unique_id}"].each do |subdir|
        params[:item][:target_host_subdir] = subdir
        params[:item][:target_host_parent_id] = site.id

        post sys_site_copy_confirm_path(format: :json), params: params
        expect(response.status).to eq 422

        # run は入力エラー時に JSON を返せない（既存の仕様）ため HTML で確認する
        post sys_site_copy_run_path, params: params
        expect(response.status).to eq 200
        expect(Sys::SiteCopyTask.first.try(:target_host_subdir)).to be_blank
      end
      expect(enqueued_jobs.size).to eq 0
    end
  end
end

describe Sys::SiteCopyJob, dbscope: :example do
  # 行単位の書式チェックをすり抜けた（または過去に登録された）不正なフォルダー名を持つアップローダー
  context "uploader node whose filename points outside the site" do
    let!(:site) { cms_site }
    let(:target_host_host) { unique_id }
    let(:escape_name) { "escape-#{unique_id}" }
    let!(:node) do
      node = create(:uploader_node_file, cur_site: site)
      # OS がパスをたどれるよう、改行と ".." を含む名前のディレクトリ（アップローダーで作成できる）を用意する
      FileUtils.mkdir_p("#{site.path}/#{node.filename}\n..")
      node.set(filename: "#{node.filename}\n../../../#{escape_name}")
      node
    end
    let(:src_outside_dir) { File.expand_path("#{site.path}/../#{escape_name}") }

    before do
      FileUtils.mkdir_p(src_outside_dir)
      File.write("#{src_outside_dir}/secret.txt", "secret")

      task = Sys::SiteCopyTask.new
      task.target_host_name = unique_id
      task.target_host_host = target_host_host
      task.target_host_domains = [ "#{unique_id}.example.jp" ]
      task.source_site_id = site.id
      task.copy_contents = ''
      task.save!
    end

    after do
      FileUtils.rm_rf(src_outside_dir)
      FileUtils.rm_rf("#{site.path}/#{node.filename.split("\n").first}\n..")
      dest_site = Cms::Site.find_by(host: target_host_host) rescue nil
      FileUtils.rm_rf(File.expand_path("#{dest_site.path}/../#{escape_name}")) if dest_site
    end

    it do
      perform_enqueued_jobs do
        ss_perform_now Sys::SiteCopyJob
      end

      dest_site = Cms::Site.find_by(host: target_host_host)
      expect(File.exist?(File.expand_path("#{dest_site.path}/../#{escape_name}"))).to be_falsey
      expect(Dir.exist?(dest_site.path) ? Dir.glob("#{dest_site.path}/**/secret.txt") : []).to be_blank

      # ファイルを省略したフォルダーを「コピーしました」と記録しない
      log = Job::Log.first
      expect(log.logs).to include(include("#{node.id}): サイト外のパスを指しているため、ファイルをコピーしません。"))
      expect(log.logs).to include(include("#{node.id}): フォルダーを作成しましたが、ファイルはコピーしていません。"))
      expect(log.logs).not_to include(include("#{node.id}): フォルダーをコピーしました。"))
    end
  end
end
