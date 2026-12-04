require 'spec_helper'

describe Cms::CheckLinksJob, dbscope: :example do
  let!(:site) { cms_site }
  let!(:user) { cms_user }
  let!(:layout) { create_cms_layout cur_site: site }
  let!(:my_page) { create :member_node_mypage, cur_site: site, layout: layout }
  let!(:my_profile) { create :member_node_my_profile, cur_site: site, cur_node: my_page, layout: layout }
  let!(:login) do
    create(
      :member_node_login, cur_site: site, layout: layout, form_auth: 'enabled', redirect_url: my_profile.url,
      twitter_oauth: "enabled", twitter_client_id: unique_id, twitter_client_secret: unique_id)
  end
  let(:ip_address) { "10.11.102.8" }

  before do
    @save_ssrf_resolver = Cms::LinkChecker.ssrf_resolver
    Cms::LinkChecker.ssrf_resolver = ->(_hostname) { [ ip_address ] }

    WebMock.disable_net_connect!(allow_localhost: true)
    ActionMailer::Base.deliveries = []
    Fs.rm_rf site.path
  end

  after do
    ActionMailer::Base.deliveries = []
    Fs.rm_rf site.path
    WebMock.reset!
    WebMock.allow_net_connect!

    Cms::LinkChecker.ssrf_resolver = @save_ssrf_resolver
  end

  context "with a member/login" do
    context "with a link to login" do
      let!(:index) do
        html = <<~HTML
          <div>
            <a href="#{login.url}">Login</a>
          </div>
        HTML
        create :cms_page, cur_site: site, layout: layout, filename: "index.html", html: html
      end

      it do
        expect { ss_perform_now described_class.bind(site_id: site.id) }.to output(/0 errors/).to_stdout

        expect(Job::Log.count).to eq 1
        Job::Log.first.tap do |log|
          prefix = "[ActiveJob] [#{described_class.name}]"
          started = log.logs.join.match(/INFO -- : \[[\w-]+\] #{Regexp.escape(prefix)} \[([\w-]+)\] Started Job/)
          expect(started).to be_present
          tags = "#{prefix} [#{started[1]}]"
          expect(log.logs).to include(/INFO -- : \[[\w-]+\] #{Regexp.escape(tags)} Completed Job/)
        end

        expect(Cms::CheckLinks::Report.all.count).to eq 1
        Cms::CheckLinks::Report.all.first.tap do |report|
          expect(report.site_id).to eq site.id
          expect(report.name).to include "実行結果"
          expect(report.link_errors.count).to eq 0
          expect(report.pages.count).to eq 0
          expect(report.nodes.count).to eq 0
        end
      end
    end

    context "with a link to my profile" do
      let!(:index) do
        html = <<~HTML
          <div>
            <a href="#{my_profile.url}">My Profile</a>
          </div>
        HTML
        create :cms_page, cur_site: site, layout: layout, filename: "index.html", html: html
      end

      it do
        expect { ss_perform_now described_class.bind(site_id: site.id) }.to output(/0 errors/).to_stdout

        expect(Job::Log.count).to eq 1
        Job::Log.first.tap do |log|
          prefix = "[ActiveJob] [#{described_class.name}]"
          started = log.logs.join.match(/INFO -- : \[[\w-]+\] #{Regexp.escape(prefix)} \[([\w-]+)\] Started Job/)
          expect(started).to be_present
          tags = "#{prefix} [#{started[1]}]"
          expect(log.logs).to include(/INFO -- : \[[\w-]+\] #{Regexp.escape(tags)} Completed Job/)
        end

        expect(Cms::CheckLinks::Report.all.count).to eq 1
        Cms::CheckLinks::Report.all.first.tap do |report|
          expect(report.site_id).to eq site.id
          expect(report.name).to include "実行結果"
          expect(report.link_errors.count).to eq 0
          expect(report.pages.count).to eq 0
          expect(report.nodes.count).to eq 0
        end
      end
    end
  end
end
