# encoding: UTF-8
# frozen_string_literal: true

require 'json'
require_relative 'wall_builder'
require_relative 'opening_tool'
require_relative 'dialog'
require_relative 'sample_floorplan'

module AutoWallVN
  SETTINGS_KEY = 'settings_json'

  class SelectionWatcher < Sketchup::SelectionObserver
    def onSelectionBulkChange(_selection)
      AutoWallVN.refresh_dialog_state
    end

    def onSelectionCleared(_selection)
      AutoWallVN.refresh_dialog_state
    end
  end

  class ModelWatcher < Sketchup::AppObserver
    def onNewModel(model)
      AutoWallVN.attach_model_observer(model)
      AutoWallVN.refresh_dialog_state
    end

    def onOpenModel(model)
      AutoWallVN.attach_model_observer(model)
      AutoWallVN.refresh_dialog_state
    end
  end

  module_function

  def load_settings
    raw = Sketchup.read_default(PLUGIN_ID, SETTINGS_KEY, nil)
    if raw.is_a?(String) && !raw.empty?
      parsed = JSON.parse(raw)
      return WallBuilder.normalize_settings(parsed)
    end
    WallBuilder::DEFAULT_SETTINGS.dup
  rescue StandardError
    WallBuilder::DEFAULT_SETTINGS.dup
  end

  def save_settings(opts)
    normalized = WallBuilder.normalize_settings(opts)
    Sketchup.write_default(PLUGIN_ID, SETTINGS_KEY, JSON.generate(normalized))
    normalized
  rescue StandardError
    WallBuilder::DEFAULT_SETTINGS.dup
  end

  def refresh_dialog_state
    DialogManager.push_state if DialogManager.visible?
  end

  def open_dialog
    DialogManager.show
  end

  def quick_build
    model = Sketchup.active_model
    opts = load_settings
    result = WallBuilder.build(model, opts)
    if result[:ok]
      Sketchup.status_text = result[:message]
    else
      UI.messagebox(result[:message])
    end
    refresh_dialog_state
    result
  end

  def activate_opening_tool(mode = :door)
    model = Sketchup.active_model
    return unless model

    model.select_tool(OpeningTool.new(mode))
  end

  def attach_model_observer(model)
    return unless model && model.selection

    @selection_watcher ||= SelectionWatcher.new
    model.selection.remove_observer(@selection_watcher)
    model.selection.add_observer(@selection_watcher)
  rescue StandardError
    nil
  end

  def setup_ui
    icons_dir = File.join(PLUGIN_DIR, 'icons')
    icon_ext = Sketchup.version.to_i >= 16 ? 'svg' : 'png'

    cmd_dialog = UI::Command.new('Mở Bảng Dựng Tường') { AutoWallVN.open_dialog }
    cmd_dialog.tooltip = 'Mở Bảng Dựng Tường (AutoWall VN)'
    cmd_dialog.status_bar_text = 'Mở bảng cấu hình dựng tường 3D thông minh từ mặt bằng CAD.'
    cmd_dialog.small_icon = File.join(icons_dir, "open_dialog.#{icon_ext}")
    cmd_dialog.large_icon = File.join(icons_dir, "open_dialog.#{icon_ext}")

    cmd_quick = UI::Command.new('Dựng Nhanh Từ Vùng Chọn') { AutoWallVN.quick_build }
    cmd_quick.tooltip = 'Dựng Nhanh Từ Vùng Chọn'
    cmd_quick.status_bar_text = 'Chạy dựng tường 3D ngay lập tức theo thông số đã lưu.'
    cmd_quick.small_icon = File.join(icons_dir, "quick_build.#{icon_ext}")
    cmd_quick.large_icon = File.join(icons_dir, "quick_build.#{icon_ext}")

    cmd_opening = UI::Command.new('Công Cụ Đục Cửa Tương Tác') { AutoWallVN.activate_opening_tool(:door) }
    cmd_opening.tooltip = 'Công Cụ Đục Cửa Tương Tác'
    cmd_opening.status_bar_text = 'Click trực tiếp lên tường 3D để đục cửa đi hoặc cửa sổ.'
    cmd_opening.small_icon = File.join(icons_dir, "opening_tool.#{icon_ext}")
    cmd_opening.large_icon = File.join(icons_dir, "opening_tool.#{icon_ext}")

    cmd_sample = UI::Command.new('Dựng Mặt Bằng Mẫu Tầng 1 (3000mm / 220mm)') do
      res = SampleFloorplan.build_floorplan_1(Sketchup.active_model)
      UI.messagebox(res[:message]) unless res[:ok]
      AutoWallVN.refresh_dialog_state
    end
    cmd_sample.status_bar_text = 'Tạo bản vẽ CAD Mặt Bằng Tầng 1 và dựng tường cao 3000mm, dày 220mm.'

    # Extensions menu
    menu = UI.menu('Extensions').add_submenu(PLUGIN_NAME)
    menu.add_item(cmd_dialog)
    menu.add_item(cmd_quick)
    menu.add_item(cmd_opening)
    menu.add_separator
    menu.add_item(cmd_sample)

    # Toolbar
    toolbar = UI::Toolbar.new('AutoWall VN')
    toolbar.add_item(cmd_dialog)
    toolbar.add_item(cmd_quick)
    toolbar.add_item(cmd_opening)
    toolbar.restore

    # Observers
    @app_watcher ||= ModelWatcher.new
    Sketchup.remove_observer(@app_watcher)
    Sketchup.add_observer(@app_watcher)
    attach_model_observer(Sketchup.active_model)
  end

  unless file_loaded?(__FILE__)
    setup_ui
    file_loaded(__FILE__)
  end
end
