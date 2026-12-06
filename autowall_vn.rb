# encoding: UTF-8
# frozen_string_literal: true

require 'sketchup.rb'
require 'extensions.rb'

module AutoWallVN
  PLUGIN_ID      = 'autowall_vn'
  PLUGIN_NAME    = 'Dựng Tường Tự Động Pro (AutoWall VN)'
  PLUGIN_VERSION = '1.0.0'
  PLUGIN_DIR     = File.join(__dir__, 'autowall_vn')

  unless file_loaded?(__FILE__)
    ext = SketchupExtension.new(PLUGIN_NAME, File.join(PLUGIN_ID, 'main'))
    ext.description = 'Chuyển đổi bản vẽ mặt bằng 2D (CAD import hoặc nét SketchUp) thành mô hình tường 3D chính xác 100%, hỗ trợ khoét cửa đi và cửa sổ thông minh. Hoạt động 100% Offline.'
    ext.version     = PLUGIN_VERSION
    ext.creator     = 'AutoWall VN'
    ext.copyright   = '2026 AutoWall VN'

    Sketchup.register_extension(ext, true)
    file_loaded(__FILE__)
  end
end
