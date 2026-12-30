class Gws::UsersController < ApplicationController
  include Gws::BaseFilter
  include Gws::CrudFilter

  model Gws::User

  prepend_view_path "app/views/sys/users"
  # navi_view "gws/main/conf_navi"
  navi_view 'gws/user_conf/navi'

  before_action :set_selected_items, only: [:destroy_all, :lock_all, :unlock_all]

  private

  def set_crumbs
    @crumbs << [t("mongoid.models.gws/user"), gws_users_path]
  end

  def set_model
    if params[:action] == 'import' || params[:action] == 'webmail_import'
      @model = Gws::UserCsv::Importer
    else
      super
    end
  end

  def fix_params
    { cur_user: @cur_user, cur_site: @cur_site }
  end

  def pre_params
    @default_readable_setting = proc do
      @item.readable_setting_range = 'public'
    end
    {}
  end

  def group_ids
    if params[:s].present? && params[:s][:group].present?
      @group = @cur_site.descendants.active.find(params[:s][:group]) rescue nil
    end
    @group ||= @cur_site
    @group_ids ||= @cur_site.descendants_and_self.active.in_group(@group).pluck(:id)
  end

  def build_form_data
    return if params[:custom].blank?

    cur_form = Gws::UserForm.find_for_site(@cur_site)
    return if cur_form.blank? || cur_form.state_closed?

    custom = params.require(:custom)
    new_column_values = cur_form.build_column_values(custom)

    if @item.persisted?
      form_data = Gws::UserFormData.site(@cur_site).user(@item).form(cur_form).order_by(id: 1, created: 1).first_or_create
      form_data.cur_site = @cur_site
      form_data.cur_form = cur_form
      form_data.cur_user = @item
    else
      form_data = Gws::UserFormData.new
      form_data.cur_site = @cur_site
      form_data.cur_form = cur_form
    end
    form_data.update_column_values(new_column_values)
    form_data
  end

  def save_form_data
    form_data = build_form_data
    return if form_data.blank?

    form_data.save
    form_data
  end

  public

  def index
    @groups = @cur_site.descendants.active.tree_sort(root_name: @cur_site.name)

    @s = OpenStruct.new(params[:s])
    @s.cur_site = @cur_site

    @items = @model.site(@cur_site).
      state(params.dig(:s, :state)).
      allow(:read, @cur_user, site: @cur_site).
      in(group_ids: group_ids).
      search(@s).
      order_by_title(@cur_site).
      page(params[:page]).per(50)
  end

  def create
    @item = @model.new get_params
    raise "403" unless @item.allowed?(:edit, @cur_user, site: @cur_site)

    form_data = build_form_data
    result = @item.valid?
    if form_data.present? && form_data.invalid?(:required_check)
      SS::Model.copy_errors(form_data, @item)
      result = false
    end

    if result
      result = @item.save
    end

    if result && form_data.present?
      form_data.cur_user = @item
      form_data.save!
    end

    render_create result
  end

  def update
    other_group_ids = Gws::Group.nin(id: Gws::Group.site(@cur_site).pluck(:id)).in(id: @item.group_ids).pluck(:id)
    other_role_ids = Gws::Role.nin(id: Gws::Role.site(@cur_site).pluck(:id)).in(id: @item.gws_role_ids).pluck(:id)

    @item.attributes = get_params
    raise "403" unless @item.allowed?(:edit, @cur_user, site: @cur_site)

    result = @item.valid?
    form_data = save_form_data
    if form_data && form_data.invalid?
      SS::Model.copy_errors(form_data, @item)
      result = false
    end

    if result
      result = @item.save

      @item.add_to_set(group_ids: other_group_ids)
      @item.add_to_set(gws_role_ids: other_role_ids)
      raise "403" unless @item.allowed?(:edit, @cur_user, site: @cur_site)
    end

    render_update result
  end

  def destroy
    raise "403" unless @item.allowed?(:delete, @cur_user, site: @cur_site)
    render_destroy @item.disabled? ? @item.destroy : @item.disable
  end

  def destroy_all
    disable_all
  end

  def download_all
    raise "403" unless @model.allowed?(:edit, @cur_user, site: @cur_site)

    if request.get? || request.head?
      @item = SS::DownloadParam.new
      render
      return
    end

    @item = SS::DownloadParam.new params.require(:item).permit(:encoding)
    if @item.invalid?
      render
      return
    end

    items = @model.unscoped.site(@cur_site).order_by_title(@cur_site)
    filename = "gws_users_#{Time.zone.now.to_i}.csv"
    webmail_support = params[:webmail_support].present?
    response.status = 200
    send_enum(
      Gws::UserCsv::Exporter.enum_csv(items, site: @cur_site, encoding: @item.encoding, webmail_support: webmail_support),
      type: "text/csv; charset=#{@item.encoding}", filename: filename
    )
  end

  def download_template
    raise "403" unless @model.allowed?(:edit, @cur_user, site: @cur_site)

    @items = @model.none
    encoding = "UTF-8"
    filename = 'gws_users_template.csv'
    webmail_support = params[:webmail_support].present?
    response.status = 200
    send_enum(
      Gws::UserCsv::Exporter.enum_csv(@items, site: @cur_site, encoding: encoding, webmail_support: webmail_support),
      type: "text/csv; charset=#{encoding}", filename: filename
    )
  end

  def import
    raise "403" unless Gws::User.allowed?(:edit, @cur_user, site: @cur_site)
    return if request.get? || request.head?

    @item = Gws::UserCsv::Importer.new get_params
    if @item.valid?
      result = @item.import
    end
    flash.now[:notice] = t("ss.notice.saved") if !result && @item.imported > 0
    render_create result, location: { action: :index }, render: { template: "import" }
  end

  def webmail_import
    raise "403" unless Gws::User.allowed?(:edit, @cur_user, site: @cur_site)
    return if request.get? || request.head?

    @item = Gws::UserCsv::Importer.new get_params
    if @item.valid?
      result = @item.import
    end
    flash.now[:notice] = t("ss.notice.saved") if !result && @item.imported > 0
    render_create result, location: { action: :index }, render: { template: "webmail_import" }
  end

  def lock_all
    entries = @items.entries
    @items = []

    entries.each do |item|
      if item.allowed?(:edit, @cur_user, site: @cur_site)
        item.attributes = fix_params
        next if item.lock
      else
        item.errors.add :base, :auth_error
      end
      @items << item
    end
    render_confirmed_all(entries.size != @items.size, notice: t('ss.notice.lock_user_all'))
  end

  def unlock_all
    entries = @items.entries
    @items = []

    entries.each do |item|
      if item.allowed?(:edit, @cur_user, site: @cur_site)
        item.attributes = fix_params
        next if item.unlock
      else
        item.errors.add :base, :auth_error
      end
      @items << item
    end
    render_confirmed_all(entries.size != @items.size, notice: t('ss.notice.unlock_user_all'))
  end

  def reset_mfa_otp
    set_item
    raise "403" unless @item.allowed?(:edit, @cur_user, site: @cur_site)

    @item.unset(:mfa_otp_secret, :mfa_otp_enabled_at)
    redirect_to url_for(action: :show), notice: t("ss.notice.reset_mfa_otp")
  end
end
