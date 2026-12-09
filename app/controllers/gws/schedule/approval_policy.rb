class Gws::Schedule::ApprovalPolicy
  include ActiveModel::API

  attr_accessor :cur_site, :cur_user, :cur_plan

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
    cur_plan.approval_member?(cur_user)
  end

  alias update? edit?
end
