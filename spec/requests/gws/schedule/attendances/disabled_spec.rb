require 'spec_helper'

describe Gws::Schedule::AttendancesController, type: :request, dbscope: :example do
  let!(:site) { gws_site }
  let!(:admin) { gws_user }
  let!(:role_plan_editor) { create :gws_role, :gws_role_schedule_plan_editor, cur_site: site }
  let!(:user1) { create :gws_user, group_ids: admin.group_ids, gws_role_ids: [ role_plan_editor.id ] }
  let!(:user2) { create :gws_user, group_ids: admin.group_ids, gws_role_ids: [ role_plan_editor.id ] }
  let!(:user3) { create :gws_user, group_ids: admin.group_ids, gws_role_ids: [ role_plan_editor.id ] }
  let!(:plan1) do
    create(
      :gws_schedule_plan, cur_site: site, attendance_check_state: "disabled", member_ids: [ user1.id, user2.id ],
      group_ids: [], user_ids: [ user1.id, user3.id ])
  end
  let(:attendance_state) { %w(attendance absence).sample }
  let(:comment_text) { "comment-#{unique_id}" }
  let(:params) do
    {
      item: {
        attendance_state: attendance_state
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

  context "a member and manager cannot edit self attendance if plan's attendance is disabled" do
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
      expect(plan1.attendances).to be_blank
      expect(plan1.comments).to be_blank

      put gws_schedule_attendance_path(site: site, plan_id: plan1, user_id: user1), params: params
      expect(response.status).to eq 404

      plan1.reload
      expect(plan1.attendances).to be_blank
      expect(plan1.comments).to be_blank
    end
  end

  context "a member but not a manager cannot edit self attendance if plan's attendance is disabled" do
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
      expect(plan1.attendances).to be_blank
      expect(plan1.comments).to be_blank

      put gws_schedule_attendance_path(site: site, plan_id: plan1, user_id: user1), params: params
      expect(response.status).to eq 404

      plan1.reload
      expect(plan1.attendances).to be_blank
      expect(plan1.comments).to be_blank
    end
  end

  context "a manager but not a member cannot edit self attendance if plan's attendance is disabled" do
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
      expect(plan1.attendances).to be_blank
      expect(plan1.comments).to be_blank

      put gws_schedule_attendance_path(site: site, plan_id: plan1, user_id: user1), params: params
      expect(response.status).to eq 404

      plan1.reload
      expect(plan1.attendances).to be_blank
      expect(plan1.comments).to be_blank
    end
  end
end
