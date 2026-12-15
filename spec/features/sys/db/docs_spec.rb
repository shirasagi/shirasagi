require 'spec_helper'

describe "sys_db_docs", type: :feature, dbscope: :example do
  let(:coll) { SS::User.collection_name.to_s }
  let!(:user1) { create(:ss_user, name: "filter-alpha", uid: "filter-alpha", email: "filter-alpha@example.jp") }
  let!(:user2) { create(:ss_user, name: "filter-beta", uid: "filter-beta", email: "filter-beta@example.jp") }
  let!(:user3) { create(:ss_user, name: "other-gamma", uid: "other-gamma", email: "other-gamma@example.jp") }

  before do
    @save_db_tool = SS.config.replace_value_at(:ss, :db_tool, { "disable" => false })
    # use_sys_db_tool は起動時に DB ツールが有効な場合のみ登録されるため、テストでは明示的に付与する
    sys_role.add_to_set(permissions: %w(use_sys_db_tool))
    login_sys_user
  end

  after do
    SS.config.replace_value_at(:ss, :db_tool, @save_db_tool)
  end

  def search(filter)
    visit sys_db_docs_path(coll: coll)
    within ".list-head" do
      fill_in "s[filter]", with: filter
      click_on I18n.t("ss.buttons.search")
    end
  end

  it "without filter" do
    visit sys_db_docs_path(coll: coll)
    within "table.index" do
      expect(page).to have_css("td", text: user1.name)
      expect(page).to have_css("td", text: user2.name)
      expect(page).to have_css("td", text: user3.name)
    end
  end

  it "with unquoted keys and string value" do
    search("{ name: \"#{user1.name}\" }")
    within "table.index" do
      expect(page).to have_css("td", text: user1.name)
      expect(page).to have_no_css("td", text: user2.name)
      expect(page).to have_no_css("td", text: user3.name)
    end
  end

  it "with operator ($regex)" do
    search('{ name: { $regex: "^filter-" } }')
    within "table.index" do
      expect(page).to have_css("td", text: user1.name)
      expect(page).to have_css("td", text: user2.name)
      expect(page).to have_no_css("td", text: user3.name)
    end
  end

  it "with numeric value and array ($in)" do
    search("{ _id: { $in: [#{user2.id}, #{user3.id}] } }")
    within "table.index" do
      expect(page).to have_no_css("td", text: user1.name)
      expect(page).to have_css("td", text: user2.name)
      expect(page).to have_css("td", text: user3.name)
    end
  end

  it "with extended json date ($date)" do
    user3.set(updated: Time.zone.parse("2000-01-01T00:00:00Z"))
    search('{ name: { $regex: "^(filter|other)-" }, updated: { $lt: { $date: "2001-01-01T00:00:00Z" } } }')
    within "table.index" do
      expect(page).to have_no_css("td", text: user1.name)
      expect(page).to have_no_css("td", text: user2.name)
      expect(page).to have_css("td", text: user3.name)
    end
  end

  it "with invalid syntax" do
    search('{ name: "unterminated }')
    expect(page).to have_no_css("table.index")
    expect(page).to have_css(".list-head", text: /found unexpected end of stream|did not find expected/)
  end

  it "with non-hash filter" do
    search("[1, 2]")
    expect(page).to have_no_css("table.index")
    expect(page).to have_css(".list-head", text: "filter must be a hash")
  end

  it "with prohibited operator ($where)" do
    search('{ $where: "sleep(100) || true" }')
    expect(page).to have_no_css("table.index")
    expect(page).to have_css(".list-head", text: I18n.t("sys.db_tool_prohibited_operator", operator: "$where"))
  end

  it "with prohibited operator nested in $expr ($function)" do
    search('{ $expr: { $function: { body: "function() { return true }", args: [], lang: "js" } } }')
    expect(page).to have_no_css("table.index")
    expect(page).to have_css(".list-head", text: I18n.t("sys.db_tool_prohibited_operator", operator: "$function"))
  end

  it "with prohibited operator nested in $or ($where)" do
    search('{ $or: [ { name: "x" }, { $where: "true" } ] }')
    expect(page).to have_no_css("table.index")
    expect(page).to have_css(".list-head", text: I18n.t("sys.db_tool_prohibited_operator", operator: "$where"))
  end

  it "with query error from server" do
    search('{ name: { $unknownop: 1 } }')
    expect(page).to have_no_css("table.index")
    expect(page).to have_css(".list-head", text: /unknown operator/i)
  end

  it "does not evaluate javascript" do
    search('{ name: (function() { return "filter-alpha" })() }')
    expect(page).to have_no_css("td", text: user1.name)
  end
end
