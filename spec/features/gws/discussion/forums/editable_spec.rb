require 'spec_helper'

describe "gws_discussion_forums", type: :feature, dbscope: :example, js: true do
  let!(:site) { gws_site }
  let!(:user1) { gws_user }
  let!(:user2) { create :gws_user, group_ids: user1.group_ids }

  let!(:forum1) { create :gws_discussion_forum, member_ids: [user1.id], user_ids: [user1.id]}
  let!(:forum2) { create :gws_discussion_forum, member_ids: [user2.id], user_ids: [user2.id] }
  let!(:name) { unique_id }

  let!(:index_path) { gws_discussion_forums_path(mode: 'editable', site: site) }
  let!(:new_path) { new_gws_discussion_forum_path(mode: 'editable', site: site) }

  let!(:show_path1) { gws_discussion_forum_path(mode: 'editable', site: site, id: forum1) }
  let!(:show_path2) { gws_discussion_forum_path(mode: 'editable', site: site, id: forum2) }

  let!(:edit_path1) { edit_gws_discussion_forum_path(mode: 'editable', site: site, id: forum1) }
  let!(:edit_path2) { edit_gws_discussion_forum_path(mode: 'editable', site: site, id: forum2) }

  let!(:delete_path1) { soft_delete_gws_discussion_forum_path(mode: 'editable', site: site, id: forum1) }
  let!(:delete_path2) { soft_delete_gws_discussion_forum_path(mode: 'editable', site: site, id: forum2) }

  before { login_gws_user }

  it "#index" do
    visit index_path
    within ".list-items" do
      expect(page).to have_css(".list-item", count: 2)
      expect(page).to have_link forum1.name
      expect(page).to have_link forum2.name
    end
  end

  it "#new" do
    visit new_path

    within "form#item-form" do
      fill_in "item[name]", with: name
      click_button I18n.t('ss.buttons.save')
    end
    wait_for_notice I18n.t("ss.notice.saved")
    expect(first('#addon-basic')).to have_text(name)
  end

  it "#show" do
    visit show_path1
    expect(first('#addon-basic')).to have_text(forum1.name)

    visit show_path2
    expect(first('#addon-basic')).to have_text(forum2.name)
  end

  it "#edit" do
    visit edit_path1

    within "form#item-form" do
      fill_in "item[name]", with: name
      click_button I18n.t('ss.buttons.save')
    end
    wait_for_notice I18n.t("ss.notice.saved")
    expect(first('#addon-basic')).to have_text(name)

    visit edit_path2
    within "form#item-form" do
      fill_in "item[name]", with: name
      click_button I18n.t('ss.buttons.save')
    end
    wait_for_notice I18n.t("ss.notice.saved")
    expect(first('#addon-basic')).to have_text(name)
  end

  it "#delete" do
    visit delete_path1
    within "form#item-form" do
      click_button I18n.t('ss.buttons.delete')
    end
    wait_for_notice I18n.t("ss.notice.deleted")

    within ".list-items" do
      expect(page).to have_css(".list-item", count: 1)
      expect(page).to have_link forum2.name
    end

    visit delete_path2
    within "form#item-form" do
      click_button I18n.t('ss.buttons.delete')
    end
    wait_for_notice I18n.t("ss.notice.deleted")

    within ".list-items" do
      expect(page).to have_no_css(".list-item")
    end
  end
end
