require 'spec_helper'

# アップローダーのフォルダーにサイト外を指すシンボリックリンクがあっても、リンク先の内容を複製先に書き出さないことの回帰テスト
describe Sys::SiteCopyJob, dbscope: :example do
  # サイトのルートディレクトリ。nil なら既定の public/sites
  let(:site_root) { nil }

  before do
    allow(Cms::Site).to receive(:root).and_return(site_root) if site_root
  end

  let!(:site) { cms_site }
  let(:target_host_host) { unique_id }
  let(:outside_dir) { "#{Rails.root}/tmp/site_copy_outside_#{unique_id}" }
  let!(:node) { create(:uploader_node_file, cur_site: site) }
  let(:src_dir) { "#{site.path}/#{node.filename}" }
  let(:dest_site) { Cms::Site.find_by(host: target_host_host) }
  let(:dest_dir) { "#{dest_site.path}/#{node.filename}" }

  before do
    FileUtils.mkdir_p(outside_dir)
    File.write("#{outside_dir}/secret.txt", "secret")

    FileUtils.mkdir_p("#{src_dir}/sub")
    File.write("#{src_dir}/regular.txt", "regular")
    File.write("#{src_dir}/sub/nested.txt", "nested")
    # サイト内を指すリンクは、リンク先の内容をコピーする
    File.symlink("regular.txt", "#{src_dir}/inner_link.txt")
    # サイト外を指すリンク
    File.symlink("#{outside_dir}/secret.txt", "#{src_dir}/outside_file")
    File.symlink(outside_dir, "#{src_dir}/outside_dir")
    File.symlink(outside_dir, "#{src_dir}/sub/nested_outside_dir")
    # リンク切れ
    File.symlink("#{outside_dir}/#{unique_id}", "#{src_dir}/dangling")
    # 循環
    File.symlink("..", "#{src_dir}/sub/loop")

    task = Sys::SiteCopyTask.new
    task.target_host_name = unique_id
    task.target_host_host = target_host_host
    task.target_host_domains = [ "#{unique_id}.example.jp" ]
    task.source_site_id = site.id
    task.copy_contents = ''
    task.save!
  end

  after do
    FileUtils.rm_rf(outside_dir)
  end

  shared_examples "copies only files inside the site" do
    it do
      # シンボリックリンク経由のルートを使っていることを確認する
      expect(site.path).to start_with("#{site_root}/") if site_root

      perform_enqueued_jobs do
        ss_perform_now Sys::SiteCopyJob
      end

      expect(File.read("#{dest_dir}/regular.txt")).to eq "regular"
      expect(File.read("#{dest_dir}/sub/nested.txt")).to eq "nested"
      expect(File.symlink?("#{dest_dir}/inner_link.txt")).to be_falsey
      expect(File.read("#{dest_dir}/inner_link.txt")).to eq "regular"

      %w(outside_file outside_dir dangling sub/nested_outside_dir).each do |path|
        expect(File.exist?("#{dest_dir}/#{path}") || File.symlink?("#{dest_dir}/#{path}")).to be_falsey
      end
      expect(Dir.glob("#{dest_site.path}/**/secret.txt")).to be_blank
      expect(Dir.glob("#{dest_dir}/**/*").select { |path| File.symlink?(path) }).to be_blank

      log = Job::Log.first
      %w(outside_file outside_dir dangling sub/nested_outside_dir).each do |path|
        expect(log.logs).to include(include("#{node.filename}/#{path}: 実体がサイト外にある（またはリンク切れの）ため、コピーしません。"))
      end
      expect(log.logs).to include(include("#{node.filename}(#{node.id}): フォルダーをコピーしました。"))
      expect(log.logs).not_to include(include('ERROR'))
    end
  end

  context "when the site root is a real directory" do
    it_behaves_like "copies only files inside the site"
  end

  # 本番環境で public/ や private/ を別ボリュームへのシンボリックリンクにしている場合を模す
  context "when the site root is reached through a symlink" do
    let(:volume_dir) { "#{Rails.root}/tmp/site_copy_volume_#{unique_id}" }
    let(:site_root) do
      FileUtils.mkdir_p(volume_dir)
      linked_root = "#{Rails.root}/tmp/site_copy_linked_#{unique_id}"
      File.symlink(volume_dir, linked_root)
      linked_root
    end

    after do
      FileUtils.rm_f(site_root)
      FileUtils.rm_rf(volume_dir)
    end

    it_behaves_like "copies only files inside the site"
  end
end
