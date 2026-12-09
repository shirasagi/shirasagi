require 'spec_helper'

describe Gws::Schedule::ApprovalsController, type: :request, dbscope: :example do
  let!(:site) { gws_site }
  let!(:admin) { gws_user }
  let!(:role_plan_editor) { create :gws_role, :gws_role_schedule_plan_editor, cur_site: site }
  let!(:user1) { create :gws_user, group_ids: admin.group_ids, gws_role_ids: [ role_plan_editor.id ] }
  let!(:user2) { create :gws_user, group_ids: admin.group_ids, gws_role_ids: [ role_plan_editor.id ] }
  let!(:user3) { create :gws_user, group_ids: admin.group_ids, gws_role_ids: [ role_plan_editor.id ] }
  let!(:user4) { create :gws_user, group_ids: admin.group_ids, gws_role_ids: [ role_plan_editor.id ] }
  let!(:user5) { create :gws_user, group_ids: admin.group_ids, gws_role_ids: [ role_plan_editor.id ] }
  let!(:facility1) do
    create(
      :gws_facility_item, cur_site: site, approval_check_state: "enabled",
      group_ids: admin.group_ids, user_ids: [ user1.id, user4.id ])
  end
  let!(:facility2) do
    create(
      :gws_facility_item, cur_site: site, approval_check_state: "enabled",
      group_ids: admin.group_ids, user_ids: [ user1.id, user4.id ])
  end
  let!(:plan1) do
    create(
      :gws_schedule_plan, cur_site: site, member_ids: [ user1.id, user2.id ],
      facility_ids: [ facility1.id, facility2.id ], group_ids: [], user_ids: [ user1.id, user3.id ])
  end
  let(:approval_state) { %w(unknown approve deny).sample }
  let(:comment_text) { "comment-#{unique_id}" }
  let(:params) do
    {
      item: {
        approval_state: approval_state, facility_id: facility1.id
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

  context "a member, approver and manger can approve it" do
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
      expect(plan1.approval_state).to eq "request"
      expect(plan1.approval_facilities).to have(2).items
      expect(plan1.approvals).to be_blank
      expect(plan1.comments).to be_blank

      put gws_schedule_facility_approval_path(site: site, plan_id: plan1, facility_id: facility1), params: params
      expect(response.status).to eq 302
      expect(response.location).to eq Addressable::URI.join(default_host, params[:redirect_to]).to_s

      plan1.reload
      case approval_state
      when "deny"
        expect(plan1.approval_state).to eq "deny"
      else
        # 全員の承認が必要なため approval_state が "approve" でも request のまま
        expect(plan1.approval_state).to eq "request"
      end
      expect(plan1.approvals).to have(1).items
      plan1.approvals.to_a[0].tap do |approval|
        expect(approval.approval_state).to eq approval_state
        expect(approval.user_id).to eq user1.id
        expect(approval.facility_id).to eq facility1.id
      end
      expect(plan1.comments).to have(1).items
      plan1.comments.to_a[0].tap do |comment|
        expect(comment.text).to eq comment_text
        expect(comment.user_id).to eq user1.id
        expect(comment.site_id).to eq site.id
        expect(comment.schedule_id).to eq plan1.id
      end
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
      expect(plan1.approval_state).to eq "request"
      expect(plan1.approvals).to be_blank
      expect(plan1.comments).to be_blank

      put gws_schedule_facility_approval_path(site: site, plan_id: plan1, facility_id: facility1), params: params
      expect(response.status).to eq 404

      plan1.reload
      expect(plan1.approval_state).to eq "request"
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
      expect(plan1.approval_state).to eq "request"
      expect(plan1.approvals).to be_blank
      expect(plan1.comments).to be_blank

      put gws_schedule_facility_approval_path(site: site, plan_id: plan1, facility_id: facility1), params: params
      expect(response.status).to eq 404

      plan1.reload
      expect(plan1.approval_state).to eq "request"
      expect(plan1.approvals).to be_blank
      expect(plan1.comments).to be_blank
    end
  end

  context "just a approver can approve it" do
    before do
      get sns_auth_token_path(format: :json)
      auth_token = response.parsed_body["auth_token"]
      post sns_login_path(format: :json), params: {
        'authenticity_token' => auth_token,
        'item[email]' => user4.email,
        'item[password]' => ss_pass
      }
    end

    it do
      plan1.reload
      expect(plan1.approval_state).to eq "request"
      expect(plan1.approvals).to be_blank
      expect(plan1.comments).to be_blank

      put gws_schedule_facility_approval_path(site: site, plan_id: plan1, facility_id: facility1), params: params
      expect(response.status).to eq 302
      expect(response.location).to eq Addressable::URI.join(default_host, params[:redirect_to]).to_s

      plan1.reload
      case approval_state
      when "deny"
        expect(plan1.approval_state).to eq "deny"
      else
        expect(plan1.approval_state).to eq "request"
      end
      expect(plan1.approvals).to have(1).items
      plan1.approvals.to_a[0].tap do |approval|
        expect(approval.approval_state).to eq approval_state
        expect(approval.user_id).to eq user4.id
        expect(approval.facility_id).to eq facility1.id
      end
      expect(plan1.comments).to have(1).items
      plan1.comments.to_a[0].tap do |comment|
        expect(comment.text).to eq comment_text
        expect(comment.user_id).to eq user4.id
        expect(comment.site_id).to eq site.id
        expect(comment.schedule_id).to eq plan1.id
      end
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
      expect(plan1.approval_state).to eq "request"
      expect(plan1.approvals).to be_blank
      expect(plan1.comments).to be_blank

      put gws_schedule_facility_approval_path(site: site, plan_id: plan1, facility_id: facility1), params: params
      expect(response.status).to eq 404

      plan1.reload
      expect(plan1.approval_state).to eq "request"
      expect(plan1.approvals).to be_blank
      expect(plan1.comments).to be_blank
    end
  end
end
