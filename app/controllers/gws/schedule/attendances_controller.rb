class Gws::Schedule::AttendancesController < ApplicationController
  include Gws::BaseFilter
  include Gws::CrudFilter
  include Gws::Memo::NotificationFilter

  model Gws::Schedule::Attendance

  navi_view "gws/schedule/main/navi"

  private

  def cur_plan
    @cur_plan ||= begin
      criteria = Gws::Schedule::Plan.all
      criteria = criteria.site(@cur_site)
      criteria = criteria.without_deleted

      plan = criteria.find(params[:plan_id])
      raise "404" unless plan.attendance_check_enabled?

      plan
    end
  end

  def target_user
    return @target_user if instance_variable_defined?(:@target_user)

    criteria = cur_plan.overall_members
    criteria = criteria.site(@cur_site)
    criteria = criteria.active
    criteria = criteria.where(id: params[:user_id])
    target_user = criteria.first
    raise '404' unless target_user

    target_user.cur_site = @cur_site
    @target_user = target_user
  end

  def fix_params
    cur_plan
    target_user

    ret = { cur_user: target_user }
    ret[:attendance_state] = params.dig(:item, :attendance_state) if params[:item].present?
    ret
  end

  def set_items
    @items ||= cur_plan.attendances
  end

  def set_item
    @item ||= begin
      set_items

      item = @items.where(user_id: target_user.id).first
      item ||= cur_plan.attendances.build
      item.attributes = fix_params
      item
    end
  end

  def policy
    @policy ||= Gws::Schedule::AttendancePolicy.new(
      cur_site: @cur_site, cur_user: @cur_user, cur_plan: cur_plan, target_user: target_user)
  end

  def post_comment
    return if params[:comment].blank?

    safe_params = params.require(:comment).permit(Gws::Schedule::Comment.permitted_fields)
    return if safe_params[:text].blank?

    safe_params.reverse_merge!(
      cur_site: @cur_site, cur_user: @cur_user, cur_schedule: cur_plan, text_type: 'plain'
    )
    Gws::Schedule::Comment.create(safe_params)
  end

  public

  def edit
    raise "403" unless policy.edit?
    @item.valid?
    render(layout: 'ss/ajax')
  end

  def update
    raise "403" unless policy.update?
    @item.attributes = get_params
    @item.in_updated = params[:_updated] if @item.respond_to?(:in_updated)

    location = SS.path_and_query(params[:redirect_to]) rescue nil
    location = gws_schedule_plan_path(site: @cur_site, id: cur_plan) if location.blank?
    render_opts = {
      location: location,
      render: { template: "edit", layout: "ss/ajax" }
    }

    result = @item.save
    if result
      post_comment
    end
    render_update result, render_opts
  end
end
