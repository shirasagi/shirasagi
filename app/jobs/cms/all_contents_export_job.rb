#frozen_string_literal: true

class Cms::AllContentsExportJob < Cms::ApplicationJob
  include SS::CsvExportBase

  queue_as do
    if SS::Lgwan.web?
      :external
    else
      :default
    end
  end

  private

  def csv_encoding
    csv_encoding = task.params["encoding"].presence if task.params.present?
    csv_encoding || "UTF-8"
  end

  def create_exporter
    truncate = task.params["truncate"].presence if task.params.present?
    truncate ||= "yes"
    truncate = truncate != "no" if truncate

    Cms::AllContent.new(site: site, truncate: truncate)
  end

  def notification_subject
    "[#{site.name}][#{I18n.t("cms.all_contents")} #{I18n.t("cms.all_content.download_tab")}] CSVダウンロード準備完了のお知らせ"
  end

  def canonical_scheme
    site.mypage_scheme.presence || (site.https == "enabled" ? "https" : "http")
  end

  def canonical_domain
    site.mypage_domain.presence || site.domain
  end
end
