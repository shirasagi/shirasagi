class Gws::Schedule::AttendancePolicy
  include ActiveModel::API

  attr_accessor :cur_site, :cur_user, :cur_plan, :target_user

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
    return false unless cur_plan.member_include?(target_user)

    return true if cur_user == target_user
    return true if cur_plan.allowed_for_managers?(:edit, cur_user, site: cur_site)
    false
  end

  alias update? edit?
end
