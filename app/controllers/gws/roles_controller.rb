class Gws::RolesController < ApplicationController
  include Gws::BaseFilter
  include Gws::CrudFilter

  model Gws::Role

  prepend_view_path "app/views/ss/roles"
  navi_view "gws/main/conf_navi"

  private

  def set_crumbs
    @crumbs << [t("mongoid.models.gws/role"), action: :index]
  end

  def fix_params
    { cur_user: @cur_user, cur_site: @cur_site }
  end

  public

  def index
    raise "403" unless @model.allowed?(:edit, @cur_user, site: @cur_site)

    @items = @model.site(@cur_site).
      allow(:edit, @cur_user, site: @cur_site).
      search(params[:s]).
      order_by(name: 1).
      page(params[:page]).per(50)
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

    csv = @model.unscoped.site(@cur_site).order_by(_id: 1).to_csv
    case @item.encoding
    when "Shift_JIS"
      csv = csv.encode("SJIS", invalid: :replace, undef: :replace)
    when "UTF-8"
      csv = SS::Csv::UTF8_BOM + csv
    end

    send_data csv, filename: "gws_roles_#{Time.zone.now.to_i}.csv"
  end

  def import
    raise "403" unless @model.allowed?(:edit, @cur_user, site: @cur_site)
    return if request.get? || request.head?

    @item = @model.new get_params
    @item.cur_site = @cur_site
    result = @item.import
    flash.now[:notice] = t("ss.notice.saved") if !result && @item.imported > 0
    render_create result, location: { action: :index }, render: { template: "import" }
  end
end
