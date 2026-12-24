module Sys::SiteCopy::CmsNodes
  extend ActiveSupport::Concern
  include SS::Copy::CmsNodes
  include Sys::SiteCopy::CmsContents

  def copy_cms_nodes
    node_ids = Cms::Node.site(@src_site).pluck(:id)
    node_ids.each do |node_id|
      node = Cms::Node.site(@src_site).find(node_id) rescue nil
      next if node.blank?
      Rails.logger.debug do
        "[copy_cms_nodes] #{node.filename}:" \
          "コピー開始 (summary_page_id=#{node.try(:summary_page_id)})"
      end
      copy_cms_node(node)
    end
  end

  def resolve_node_reference(id)
    cache(:nodes, id) do
      src_node = Cms::Node.site(@src_site).find(id) rescue nil
      if src_node.blank?
        Rails.logger.warn("#{id}: 参照されているフォルダーが存在しません。")
        return nil
      end

      dest_node = copy_cms_node(src_node)
      dest_node.try(:id)
    end
  end

  private

  # フォルダー名に ".." などが含まれていてもサイト外を読み書きしないようにする
  def node_files_copyable?(src_node, dest_node)
    src_dir_path = @src_site.path + '/' + src_node.filename
    dest_dir_path = @dest_site.path + '/' + dest_node.filename
    if path_in_site?(@src_site, src_dir_path) && path_in_site?(@dest_site, dest_dir_path) &&
       (!::File.exist?(src_dir_path) || real_path_in_site?(@src_site, src_dir_path))
      return true
    end

    @task.log("#{src_node.filename}(#{src_node.id}): サイト外のパスを指しているため、ファイルをコピーしません。")
    false
  end

  def copy_node_files(src_node, dest_node)
    # ディレクトリ複製
    src_dir_path = @src_site.path + '/' + src_node.filename
    dest_dir_path = @dest_site.path + '/' + dest_node.filename

    return unless Dir.exist?(src_dir_path)

    copy_node_dir_entries(src_dir_path, dest_dir_path, [])
  end

  # フォルダー内のエントリーを再帰的にコピーする。
  # シンボリックリンクはリンク先の内容をコピーするが、実体がコピー元サイトの外にあるもの（リンク切れを含む）はコピーしない。
  # 判定は実パス同士で行うため、public/ や private/ が別ボリュームへのシンボリックリンクであっても誤判定しない。
  def copy_node_dir_entries(src_dir_path, dest_dir_path, ancestors)
    real_dir_path = ::File.realpath(src_dir_path)
    # シンボリックリンクによる循環を避ける
    return if ancestors.include?(real_dir_path)

    ancestors += [ real_dir_path ]
    ::FileUtils.mkdir_p(dest_dir_path)
    Dir.children(src_dir_path).sort.each do |filename|
      src_path = src_dir_path + '/' + filename
      dest_path = dest_dir_path + '/' + filename

      unless real_path_in_site?(@src_site, src_path)
        site_relative_path = src_path.delete_prefix(@src_site.path + '/')
        @task.log("#{site_relative_path}: 実体がサイト外にある（またはリンク切れの）ため、コピーしません。")
        next
      end

      if ::File.directory?(src_path)
        copy_node_dir_entries(src_path, dest_path, ancestors)
      elsif ::File.file?(src_path)
        Rails.logger.debug("#{src_path}: ファイルをコピーします。")
        ::FileUtils.cp(src_path, dest_path)
        Rails.logger.info("#{src_path}: ファイルをコピーしました。")
      end
    end
  end

  def path_in_site?(site, path)
    site_path = ::File.expand_path(site.path)
    path = ::File.expand_path(path)
    path.start_with?(site_path + '/')
  end

  # シンボリックリンクを解決した実パスで、サイト配下にあるかを判定する
  def real_path_in_site?(site, path)
    site_path = ::File.realpath(site.path)
    path = ::File.realpath(path)
    path.start_with?(site_path + '/')
  rescue SystemCallError
    false
  end

  def copy_inquiry_columns(src_node, dest_node)
    Inquiry::Column.where(site_id: @src_site.id, node_id: src_node.id).order_by(updated: 1).each do |src_inquiry_column|
      Rails.logger.debug("#{src_inquiry_column.name}(#{src_inquiry_column.id}): Inquiry::Column をコピーします。")
      attributes = src_inquiry_column.attributes.slice(*Inquiry::Column.fields.keys)
      attributes = attributes.except("id", "_id", "node_id", "site_id", "created", "updated")
      dest_inquiry_column = Inquiry::Column.new attributes
      dest_inquiry_column.cur_site = @dest_site
      dest_inquiry_column.site_id = @dest_site.id
      # dest_inquiry_column.cur_node = dest_node
      dest_inquiry_column.node_id = dest_node.id
      dest_inquiry_column.save!
      Rails.logger.info("#{src_inquiry_column.name}(#{src_inquiry_column.id}): Inquiry::Column をコピーしました。")
    end
  end

  def copy_ezine_columns(src_node, dest_node)
    Ezine::Column.where(site_id: @src_site.id, node_id: src_node.id).order_by(updated: 1).each do |src_ezine_column|
      Rails.logger.debug("#{src_ezine_column.name}(#{src_ezine_column.id}): Ezine::Column をコピーします。")
      attributes = src_ezine_column.attributes.slice(*Ezine::Column.fields.keys)
      attributes = attributes.except("id", "_id", "node_id", "site_id", "created", "updated")
      dest_ezine_column = Ezine::Column.new attributes
      dest_ezine_column.cur_site = @dest_site
      dest_ezine_column.site_id = @dest_site.id
      dest_ezine_column.cur_node = dest_node
      dest_ezine_column.node_id = dest_node.id
      dest_ezine_column.save!
      Rails.logger.info("#{src_ezine_column.name}(#{src_ezine_column.id}): Ezine::Column をコピーしました。")
    end
  end
end
