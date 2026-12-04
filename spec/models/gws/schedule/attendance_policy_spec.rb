require 'spec_helper'

RSpec.describe Gws::Schedule::AttendancePolicy, type: :model, dbscope: :example do
  let!(:site) { gws_site }
  let!(:admin) { gws_user }
  let!(:role_plan_editor) { create :gws_role, :gws_role_schedule_plan_editor, cur_site: site }
  let!(:user1) { create :gws_user, group_ids: admin.group_ids, gws_role_ids: [ role_plan_editor.id ] }
  let!(:user2) { create :gws_user, group_ids: admin.group_ids, gws_role_ids: [ role_plan_editor.id ] }
  let!(:user3) { create :gws_user, group_ids: admin.group_ids, gws_role_ids: [ role_plan_editor.id ] }
  let!(:user4) { create :gws_user, group_ids: admin.group_ids, gws_role_ids: [ role_plan_editor.id ] }
  let!(:plan1) do
    create(
      :gws_schedule_plan, cur_site: site, attendance_check_state: attendance_check_state, member_ids: [ user1.id, user2.id ],
      group_ids: [], user_ids: [ user1.id, user3.id ])
  end

  describe ".edit?" do
    context "when attendance_check_state is disabled" do
      let(:attendance_check_state) { "disabled" }

      it do
        expect(described_class.edit?(cur_site: site, cur_user: user1, cur_plan: plan1, target_user: user2)).to be_falsey
        expect(described_class.edit?(cur_site: site, cur_user: user2, cur_plan: plan1, target_user: user2)).to be_falsey
        expect(described_class.edit?(cur_site: site, cur_user: user3, cur_plan: plan1, target_user: user2)).to be_falsey
        expect(described_class.edit?(cur_site: site, cur_user: user4, cur_plan: plan1, target_user: user2)).to be_falsey
      end
    end

    context "when attendance_check_state is enabled and skip_member_include is false" do
      let(:attendance_check_state) { "enabled" }

      it do
        [
          { cur_user: user1, target_user: user1, expected: be_truthy },
          { cur_user: user1, target_user: user2, expected: be_truthy },
          { cur_user: user1, target_user: user3, expected: be_falsey },
          { cur_user: user1, target_user: user4, expected: be_falsey },
          { cur_user: user2, target_user: user1, expected: be_falsey },
          { cur_user: user2, target_user: user2, expected: be_truthy },
          { cur_user: user2, target_user: user3, expected: be_falsey },
          { cur_user: user2, target_user: user4, expected: be_falsey },
          { cur_user: user3, target_user: user1, expected: be_truthy },
          { cur_user: user3, target_user: user2, expected: be_truthy },
          { cur_user: user3, target_user: user3, expected: be_falsey },
          { cur_user: user3, target_user: user4, expected: be_falsey },
          { cur_user: user4, target_user: user1, expected: be_falsey },
          { cur_user: user4, target_user: user2, expected: be_falsey },
          { cur_user: user4, target_user: user3, expected: be_falsey },
          { cur_user: user4, target_user: user4, expected: be_falsey },
        ].each do |test_case|
          plan1_copy = Gws::Schedule::Plan.find(plan1.id)
          expect(plan1_copy.errors).to be_blank

          expected = test_case.delete(:expected)
          kwargs = test_case.merge(cur_site: site, cur_plan: plan1_copy)
          expect(described_class.edit?(**kwargs)).to expected

          expect(plan1_copy.errors).to be_blank
        end
      end
    end

    context "when attendance_check_state is enabled and skip_member_include is true" do
      let(:attendance_check_state) { "enabled" }

      it do
        [
          { cur_user: user1, target_user: user1, expected: be_truthy },
          { cur_user: user1, target_user: user2, expected: be_truthy },
          { cur_user: user1, target_user: user3, expected: be_truthy },
          { cur_user: user1, target_user: user4, expected: be_truthy },
          { cur_user: user2, target_user: user1, expected: be_falsey },
          { cur_user: user2, target_user: user2, expected: be_truthy },
          { cur_user: user2, target_user: user3, expected: be_falsey },
          { cur_user: user2, target_user: user4, expected: be_falsey },
          { cur_user: user3, target_user: user1, expected: be_truthy },
          { cur_user: user3, target_user: user2, expected: be_truthy },
          { cur_user: user3, target_user: user3, expected: be_truthy },
          { cur_user: user3, target_user: user4, expected: be_truthy },
          { cur_user: user4, target_user: user1, expected: be_falsey },
          { cur_user: user4, target_user: user2, expected: be_falsey },
          { cur_user: user4, target_user: user3, expected: be_falsey },
          { cur_user: user4, target_user: user4, expected: be_truthy },
        ].each do |test_case|
          plan1_copy = Gws::Schedule::Plan.find(plan1.id)
          expect(plan1_copy.errors).to be_blank

          expected = test_case.delete(:expected)
          kwargs = test_case.merge(cur_site: site, cur_plan: plan1_copy, skip_member_include: true)
          expect(described_class.edit?(**kwargs)).to expected

          expect(plan1_copy.errors).to be_blank
        end
      end
    end
  end

  describe ".foo" do
    let(:attendance_check_state) { "enabled" }

    it do
      expect do
        described_class.foo(cur_site: site, cur_user: user4, cur_plan: plan1, target_user: user4)
      end.to raise_error NoMethodError
    end
  end

  describe ".foo?" do
    let(:attendance_check_state) { "enabled" }

    it do
      expect do
        described_class.foo?(cur_site: site, cur_user: user4, cur_plan: plan1, target_user: user4)
      end.to raise_error NoMethodError
    end
  end
end
