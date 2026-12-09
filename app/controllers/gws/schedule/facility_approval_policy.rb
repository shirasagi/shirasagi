class Gws::Schedule::FacilityApprovalPolicy
  include ActiveModel::API

  attr_accessor :cur_site, :cur_user, :cur_facility, :cur_plan

  class << self
    def method_missing(name, *args, **kwargs, &block)
      return super if args.present? || block.present?
      return super unless name.end_with?("?")

      policy = new(**kwargs)
      return super unless policy.respond_to?(name)

      policy.public_send(name)
    end

    def respond_to_missing?(name, *)
      return super unless name.end_with?("?")

      empty_policy = new
      empty_policy.respond_to?(name) || super
    end
  end

  def edit?
    return false unless cur_plan.facility_ids.include?(cur_facility.id)
    return false unless cur_facility.active?
    return false unless cur_facility.approval_check_state == "enabled"
    return false unless cur_facility.user_ids.include?(cur_user.id)
    true
  end

  alias update? edit?
end
