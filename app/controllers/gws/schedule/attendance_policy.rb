class Gws::Schedule::AttendancePolicy
  include ActiveModel::API

  attr_accessor :cur_site, :cur_user, :cur_plan, :target_user

  # target_user が member であることが確実に分かっている場合 skip_member_include を true にすることで、
  # DBアクセス回数を減らすことができます。ループ内で繰り返しポリシーを判定する場合は、相当数の削減になります。
  attr_accessor :skip_member_include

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
    return false unless cur_plan.attendance_check_enabled?
    unless skip_member_include
      return false unless cur_plan.member_include?(target_user)
    end

    return true if cur_user == target_user
    return true if cur_plan.allowed_for_managers?(:edit, cur_user, site: cur_site, adds_error: false)
    false
  end

  alias update? edit?
end
