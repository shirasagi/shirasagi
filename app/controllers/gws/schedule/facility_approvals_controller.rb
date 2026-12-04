class Gws::Schedule::FacilityApprovalsController < ApplicationController
  include Gws::BaseFilter
  include Gws::CrudFilter
  #include Gws::Memo::NotificationFilter

  model Gws::Schedule::Approval

  navi_view "gws/schedule/main/navi"

  private

  def cur_facility
    @cur_facility ||= begin
      criteria = Gws::Facility::Item.all
      criteria = criteria.site(@cur_site)
      criteria = criteria.active
      criteria = criteria.where(approval_check_state: "enabled", user_ids: @cur_user.id)
      criteria.find(params[:facility_id])
    end
  end

  def cur_plan
    @cur_plan ||= begin
      criteria = Gws::Schedule::Plan.all
      criteria = criteria.site(@cur_site)
      criteria = criteria.without_deleted
      criteria = criteria.where(facility_ids: cur_facility.id)
      criteria.find(params[:plan_id])
    end
  end

  def fix_params
    ret = { cur_user: @cur_user, facility_id: cur_facility.id }
    ret[:approval_state] = params.dig(:item, :approval_state) if params[:item].present?
    ret
  end

  def set_items
    @items ||= cur_plan.approvals.where(user_id: @cur_user.id, facility_id: cur_facility.id)
  end

  def set_item
    @item ||= begin
      set_items

      item = @items.first
      item ||= cur_plan.approvals.build
      item.attributes = fix_params
      item
    end
  end

  def policy
    @policy ||= Gws::Schedule::FacilityApprovalPolicy.new(
      cur_site: @cur_site, cur_user: @cur_user, cur_facility: cur_facility, cur_plan: cur_plan)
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

  def send_approval_approve_mail
    exclusion_user_ids = cur_plan.members.reject{ |user| user.use_notice?(cur_plan) }.map(&:id)
    exclusion_user_ids << @cur_user.id
    exclusion_user_ids.uniq!

    Gws::Schedule::Notifier::Approval.deliver_approve!(
      cur_site: @cur_site, cur_group: @cur_group, cur_user: @cur_user,
      to_users: cur_plan.members.nin(id: exclusion_user_ids), item: cur_plan,
      url: gws_schedule_plan_url(id: cur_plan),
      comment: params.dig(:comment, :text)
    ) rescue nil
  end

  def send_approval_deny_mail
    exclusion_user_ids = cur_plan.members.reject{ |user| user.use_notice?(cur_plan) }.map(&:id)
    exclusion_user_ids << @cur_user.id
    exclusion_user_ids.uniq!

    Gws::Schedule::Notifier::Approval.deliver_remand!(
      cur_site: @cur_site, cur_group: @cur_group, cur_user: @cur_user,
      to_users: cur_plan.members.nin(id: exclusion_user_ids), item: cur_plan,
      url: gws_schedule_plan_url(id: cur_plan),
      comment: params.dig(:comment, :text)
    ) rescue nil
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
    #@item.in_updated = params[:_updated] if @item.respond_to?(:in_updated)
    @item.updated = Time.zone.now

    location = SS.path_and_query(params[:redirect_to]) rescue nil
    location = gws_schedule_plan_path(site: @cur_site, id: cur_plan) if location.blank?
    render_opts = {
      location: location,
      render: { template: "edit", layout: "ss/ajax" }
    }

    result = @item.save
    if result
      post_comment

      # cur_plan = self.cur_plan.class.find(self.cur_plan.id) # nocache
      cur_plan.update_approval_state(@cur_user)
      if cur_plan.approval_state == 'approve'
        send_approval_approve_mail
      elsif cur_plan.approval_state == 'deny'
        send_approval_deny_mail
      end
    end
    render_update result, render_opts
  end
end
