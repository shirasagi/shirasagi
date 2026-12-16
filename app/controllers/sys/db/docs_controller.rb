class Sys::Db::DocsController < ApplicationController
  include Sys::BaseFilter
  include Sys::CrudFilter
  include Sys::DbFilter

  menu_view nil
  helper_method :coll

  before_action :set_search, only: :index

  private

  def coll
    @coll ||= db[params[:coll]]
  end

  def set_crumbs
    @crumbs << [ t("sys.db_tool"), sys_db_path ]
    @crumbs << [ coll.name, sys_db_docs_path(coll: coll.name) ]
  end

  def set_search
    @s ||= OpenStruct.new params[:s]
  end

  def set_item
    id = params[:id]
    if id.numeric? && !BSON::ObjectId.legal?(id)
      id = id.to_i
    elsif id.length == 24
      id = BSON::ObjectId.from_string(id)
    end

    ## http://api.mongodb.com/ruby/current/Mongo/Collection.html
    raise "404" unless @item = coll.find(_id: id).first
  end

  def parse_filter(source)
    filter = YAML.safe_load(source)
    raise ArgumentError, "filter must be a hash" unless filter.is_a?(Hash)

    filter = BSON::ExtJSON.parse_obj(filter, mode: :bson)
    validate_filter_operators!(filter)
    filter
  end

  def validate_filter_operators!(value)
    case value
    when Hash
      value.each do |key, child|
        if Sys::DbFilter::PROHIBITED_OPERATORS.include?(key.to_s)
          raise ArgumentError, t("sys.db_tool_prohibited_operator", operator: key)
        end
        validate_filter_operators!(child)
      end
    when Array
      value.each { |child| validate_filter_operators!(child) }
    end
  end

  public

  def index
    limit = 50
    page = params[:page].try { |page| page.to_i - 1 } || 0
    offset = page * limit

    if @s.filter.present?
      begin
        filter = parse_filter(@s.filter)
      rescue => e
        @filter_error = e.to_s
        render
        return
      end
    end

    begin
      @items = coll.find(filter, limit: limit, skip: offset, max_time_ms: Sys::DbFilter::MAX_TIME_MS)
      total_count = @items.count(max_time_ms: Sys::DbFilter::MAX_TIME_MS)
      @items = Kaminari.paginate_array(@items.to_a, limit: limit, offset: offset, total_count: total_count)
    rescue Mongo::Error::OperationFailure => e
      @filter_error = e.message
      render
      return
    end

    @fields = []
    @items.each { |item| @fields |= item.keys }
  end

  def show
    render
  end

  def new
    raise
  end

  def create
    raise
  end

  def update
    raise
  end

  def destroy
    raise
  end

  def indexes
    render
  end

  def stats
    render
  end
end
