#frozen_string_literal: true

module Sys
  module_function

  def db_tool_enabled?
    config = SS.config.ss.db_tool
    config.present? && !config["disable"]
  end
end
