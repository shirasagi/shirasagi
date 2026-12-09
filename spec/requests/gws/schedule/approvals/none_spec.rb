require 'spec_helper'

describe Gws::Schedule::ApprovalsController, type: :request, dbscope: :example do
  let!(:site) { gws_site }
  let!(:admin) { gws_user }
  let!(:role_plan_editor) { create :gws_role, :gws_role_schedule_plan_editor, cur_site: site }
  let!(:user1) { create :gws_user, group_ids: admin.group_ids, gws_role_ids: [ role_plan_editor.id ] }
  let!(:user2) { create :gws_user, group_ids: admin.group_ids, gws_role_ids: [ role_plan_editor.id ] }
  let!(:user3) { create :gws_user, group_ids: admin.group_ids, gws_role_ids: [ role_plan_editor.id ] }
  let!(:user5) { create :gws_user, group_ids: admin.group_ids, gws_role_ids: [ role_plan_editor.id ] }
  let!(:plan1) do
    create(
      :gws_schedule_plan, cur_site: site, member_ids: [ user1.id, user2.id ],
      group_ids: [], user_ids: [ user1.id, user3.id ])
  end
  let(:approval_state) { %w(unknown approve deny).sample }
  let(:comment_text) { "comment-#{unique_id}" }
  let(:params) do
    {
      item: {
        approval_state: approval_state
      },
      comment: {
        text: comment_text
      },
      redirect_to: gws_schedule_plan_path(site: site, id: plan1)
    }
  end
  let(:default_host) do
    default_host = nil
    Capybara.configure do |config|
      default_host = config.default_host
    end
    default_host
  end

  context "a member and manger cannot approve it" do
    before do
      get sns_auth_token_path(format: :json)
      auth_token = response.parsed_body["auth_token"]
      post sns_login_path(format: :json), params: {
        'authenticity_token' => auth_token,
        'item[email]' => user1.email,
        'item[password]' => ss_pass
      }
    end

    it do
      plan1.reload
      expect(plan1.approval_state).to be_blank
      expect(plan1.approvals).to be_blank
      expect(plan1.comments).to be_blank

      put gws_schedule_approval_path(site: site, plan_id: plan1, user_id: user1), params: params
      expect(response.status).to eq 404

      plan1.reload
      expect(plan1.approval_state).to be_blank
      expect(plan1.approvals).to be_blank
      expect(plan1.comments).to be_blank
    end
  end

  context "just a member cannot approve it" do
    before do
      get sns_auth_token_path(format: :json)
      auth_token = response.parsed_body["auth_token"]
      post sns_login_path(format: :json), params: {
        'authenticity_token' => auth_token,
        'item[email]' => user2.email,
        'item[password]' => ss_pass
      }
    end

    it do
      plan1.reload
      expect(plan1.approval_state).to be_blank
      expect(plan1.approvals).to be_blank
      expect(plan1.comments).to be_blank

      put gws_schedule_approval_path(site: site, plan_id: plan1, user_id: user2), params: params
      expect(response.status).to eq 404

      plan1.reload
      expect(plan1.approval_state).to be_blank
      expect(plan1.approvals).to be_blank
      expect(plan1.comments).to be_blank
    end
  end

  context "just a manager cannot approve it" do
    before do
      get sns_auth_token_path(format: :json)
      auth_token = response.parsed_body["auth_token"]
      post sns_login_path(format: :json), params: {
        'authenticity_token' => auth_token,
        'item[email]' => user3.email,
        'item[password]' => ss_pass
      }
    end

    it do
      plan1.reload
      expect(plan1.approval_state).to be_blank
      expect(plan1.approvals).to be_blank
      expect(plan1.comments).to be_blank

      put gws_schedule_approval_path(site: site, plan_id: plan1, user_id: user3), params: params
      expect(response.status).to eq 404

      plan1.reload
      expect(plan1.approval_state).to be_blank
      expect(plan1.approvals).to be_blank
      expect(plan1.comments).to be_blank
    end
  end

  context "a non-party user cannot approve it" do
    before do
      get sns_auth_token_path(format: :json)
      auth_token = response.parsed_body["auth_token"]
      post sns_login_path(format: :json), params: {
        'authenticity_token' => auth_token,
        'item[email]' => user5.email,
        'item[password]' => ss_pass
      }
    end

    it do
      plan1.reload
      expect(plan1.approval_state).to be_blank
      expect(plan1.approvals).to be_blank
      expect(plan1.comments).to be_blank

      put gws_schedule_approval_path(site: site, plan_id: plan1, user_id: user5), params: params
      expect(response.status).to eq 404

      plan1.reload
      expect(plan1.approval_state).to be_blank
      expect(plan1.approvals).to be_blank
      expect(plan1.comments).to be_blank
    end
  end
end
