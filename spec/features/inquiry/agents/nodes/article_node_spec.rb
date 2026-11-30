require 'spec_helper'

describe "inquiry responses under article", type: :feature, dbscope: :example, js: true do
  let!(:site) { cms_site }
  let!(:editor_role) do
    permissions = %w(
      read_private_cms_nodes
      read_private_article_pages edit_private_article_pages
      read_private_inquiry_answers edit_private_inquiry_answers)
    create :cms_role, cur_site: site, name: unique_id, permissions: permissions
  end
  let!(:admin_group) { cms_group }
  let!(:editor_group1) do
    create(
      :cms_group, name: "#{admin_group.name}/#{unique_id}",
      contact_groups: [{ name: unique_id, contact_email: unique_email, main_state: "main" }])
  end
  let!(:editor_group2) do
    create(
      :cms_group, name: "#{admin_group.name}/#{unique_id}",
      contact_groups: [{ name: unique_id, contact_email: unique_email, main_state: "main" }])
  end
  let!(:editor_user1) do
    create(:cms_test_user, group_ids: [ editor_group1.id ], cms_role_ids: [ editor_role.id ])
  end
  let!(:editor_user2) do
    create(:cms_test_user, group_ids: [ editor_group2.id ], cms_role_ids: [ editor_role.id ])
  end
  let!(:layout) { create_cms_layout cur_site: site, page_name: true }

  let(:inquiry_sent) { "お問い合わせを受け付けました。" }
  let!(:inquiry_form) do
    create(
      :inquiry_node_form, cur_site: site, layout: layout, inquiry_sent_html: "<p>#{inquiry_sent}</p>",
      inquiry_captcha: 'disabled', notice_state: 'enabled', notice_emails: [ unique_email ],
      reply_state: 'enabled', reply_subject: "sbj-#{unique_id}", from_email: unique_email, from_name: "from-#{unique_id}",
      group_ids: [ admin_group.id, editor_group1.id, editor_group2.id ]
    )
  end

  let!(:article_node) do
    create(
      :article_node_page, cur_site: site, layout: layout,
      group_ids: [ admin_group.id, editor_group1.id, editor_group2.id ])
  end
  let!(:article_page1) do
    create(
      :article_page, cur_site: site, cur_node: article_node, layout: layout,
      contact_state: "show", contact_group: editor_group1, contact_group_contact: editor_group1.contact_groups.first,
      group_ids: [ editor_group1.id, editor_group2.id ])
  end

  before do
    inquiry_form.columns.create! attributes_for(:inquiry_column_name).reverse_merge(cur_site: site)
    inquiry_form.reload

    site.update!(inquiry_form: inquiry_form)
    site.reload

    FileUtils.rm_rf inquiry_form.path
    FileUtils.rm_rf article_node.path

    ActionMailer::Base.deliveries = []
  end

  after do
    ActionMailer::Base.deliveries = []
  end

  context "specs for article page inquiries" do
    let(:answer1) { unique_id }

    it do
      visit article_page1.full_url
      within ".inquiry-form" do
        click_on I18n.t("contact.view.inquiry_form")
      end

      # page's title should contain editor_group1.section_name
      expect(page).to have_css("#ss-page-name", text: "#{editor_group1.section_name} #{inquiry_form.name}")
      within 'div.inquiry-form' do
        # page's form should contain group id and page id
        expect(first('[name="group"]').value).to eq article_page1.contact_group.id.to_s
        expect(first('[name="page"]').value).to eq article_page1.id.to_s
        within 'div.columns' do
          fill_in "item[1]", with: answer1
        end
        click_on I18n.t('inquiry.confirm')
      end

      within 'div.inquiry-form.confirm' do
        within 'div.columns' do
          expect(find("[name='item[1]']")['value']).to eq answer1
        end
        within 'footer.send' do
          click_on I18n.t('inquiry.submit')
        end
      end
      expect(page).to have_content(inquiry_sent)

      expect(Inquiry::Answer.site(site).count).to eq 1
      answer = Inquiry::Answer.first
      expect(answer.node_id).to eq inquiry_form.id
      expect(answer.source_url).to be_blank
      expect(answer.source_name).to be_blank
      expect(answer.closed).to be_blank
      expect(answer.state).to eq "open"
      expect(answer.comment).to be_blank
      expect(answer.inquiry_page_url).to eq article_page1.url
      expect(answer.inquiry_page_name).to eq article_page1.name
      expect(answer.member).to be_nil
      expect(answer.data.count).to eq 1
      expect(answer.data[0].value).to eq answer1
      expect(answer.data[0].confirm).to be_blank
      # 連絡先に設定したグループが回答の管理グループとなる；ページの管理グループではない
      expect(answer.group_ids).to eq [ article_page1.contact_group.id ]

      expect(ActionMailer::Base.deliveries.count).to eq 1
      ActionMailer::Base.deliveries[0].tap do |mail|
        expect(mail_subject(mail)).to eq "[自動通知]#{inquiry_form.name} - #{site.name}"
        expect(mail.from).to have(1).items
        expect(mail.from).to include(inquiry_form.from_email)
        expect(mail.to).to have(1).items
        # 連絡先に設定したメールアドレスへ通知を送る；管理グループ宛ではない
        expect(mail.to).to eq [ article_page1.contact_group.contact_groups.first.contact_email ]
        expect(mail.cc).to be_blank
        expect(mail.bcc).to be_blank
        mail_body(mail).tap do |body|
          expect(body).to include "「#{inquiry_form.name}」に入力がありました。"
          expect(body).to include inquiry_answer_path(site: site, cid: inquiry_form, id: answer)
        end
        expect(mail.message_id).to end_with("@#{site.domain.sub(/:.*$/, '')}.mail")
      end
    end
  end
end
