class Cms::Node::CopyNodesController < ApplicationController
  include Cms::BaseFilter
  include SS::JobFilter

  navi_view "cms/node/main/navi"
  model Cms::CopyNodesTask

  private

  def job_class
    Cms::Node::CopyNodesJob
  end

  def job_bindings
    {
      site_id: @cur_site.id,
      node_id: @cur_node.id
    }
  end

  def job_options
    {
      target_node_name: @item.target_node_name, target_node_index_name: @item.target_node_index_name,
      target_node_filename: @item.target_node_filename
    }
  end

  def task_name
    job_class.task_name
  end

  def set_item
    @item = Cms::CopyNodesTask.find_or_initialize_by name: task_name, site_id: @cur_site.id, node_id: @cur_node.id
  end

  def get_params
    params.require(:item).permit(@model.permitted_fields)
  end

  def check_source_permission
    raise "403" unless @cur_node.allowed?(:edit, @cur_user, site: @cur_site)
  end

  def check_target_permission
    parent = @item.target_parent_node
    return if parent.blank?

    raise "403" unless parent.allowed?(:edit, @cur_user, site: @cur_site)
  end

  public

  def index
    check_source_permission
    set_item

    prefix = I18n.t("workflow.cloned_name_prefix")
    @item.target_node_name = "[#{prefix}] #{@cur_node.name}"
    @item.target_node_index_name = "[#{prefix}] #{@cur_node.index_name}" if @cur_node.index_name.present?

    respond_to do |format|
      format.html { render }
      format.json { render template: "ss/tasks/index", content_type: json_content_type, locals: { item: @item } }
    end
  end

  def run
    check_source_permission
    set_item
    @item.attributes = get_params

    check_target_permission if @item.valid?

    if @item.save
      job_class.bind(job_bindings).perform_later(job_options)

      respond_to do |format|
        format.html { redirect_to({ action: :index }, { notice: I18n.t('cms.copy_nodes.started_job') }) }
        format.json { render json: @item.to_json, status: :created, content_type: json_content_type }
      end
    else
      respond_to do |format|
        format.html { render action: :index }
        format.json { render json: @item.errors.full_messages, status: :unprocessable_content, content_type: json_content_type }
      end
    end
  end
end
