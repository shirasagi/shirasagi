class Cms::CopyNodesTask
  include SS::Model::Task

  field :target_node_name, type: String
  field :target_node_index_name, type: String
  field :target_node_filename, type: String
  belongs_to :node, class_name: "Cms::Node"

  VALID_FILENAME_REGEX = /\A([\w-]+\/)*[\w-]+\z/

  permit_params :target_node_name, :target_node_index_name, :target_node_filename

  validates :target_node_name, presence: true
  validates :target_node_filename, presence: true
  validate :validate_node_filename

  def target_parent_node
    return if target_node_filename.blank? || !target_node_filename.include?("/")

    Cms::Node.where(site_id: site_id, filename: ::File.dirname(target_node_filename)).first
  end

  private

  def validate_node_filename
    return if target_node_filename.blank?

    # 改行などを含む値でサイト外のパスを指定されないよう、文字列全体を検証する
    unless VALID_FILENAME_REGEX.match?(target_node_filename)
      errors.add :target_node_filename, :invalid
      return
    end

    dirname = target_node_filename.match(/(.*\/)*(.+)/)[1]
    if Cms::Node.where(filename: target_node_filename, site_id: self.site_id).exists?
      errors.add :target_node_filename, :duplicate
    elsif dirname.present? && !Cms::Node.where(filename: dirname.gsub(/\/$/, ""), site_id: self.site_id).exists?
      errors.add :target_node_filename, :not_found_parent_nodes, name: dirname.gsub(/\/$/, "")
    end
  end
end
