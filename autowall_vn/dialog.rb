# encoding: UTF-8
# frozen_string_literal: true

require 'json'

module AutoWallVN
  # Manages the UI::HtmlDialog control panel and bidirectional SketchUp-JS communication.
  module DialogManager
    DIALOG_TITLE = 'Dựng Tường Tự Động Pro — AutoWall VN'
    PREF_KEY = 'AutoWallVN_MainDialog'

    module_function

    def show
      if @dialog && @dialog.visible?
        @dialog.bring_to_front
        push_state
        return
      end

      @dialog = UI::HtmlDialog.new(
        dialog_title: DIALOG_TITLE,
        preferences_key: PREF_KEY,
        scrollable: true,
        resizable: true,
        width: 390,
        height: 740,
        min_width: 350,
        min_height: 540,
        style: UI::HtmlDialog::STYLE_DIALOG
      )

      html_path = File.join(PLUGIN_DIR, 'ui', 'index.html')
      @dialog.set_file(html_path)
      register_callbacks(@dialog)
      @dialog.show
    end

    def visible?
      @dialog && @dialog.visible?
    end

    def push_state
      return unless visible?

      payload = build_state_payload
      js = "window.AutoWallApp && window.AutoWallApp.hydrate(#{JSON.generate(payload)});"
      @dialog.execute_script(js)
    rescue StandardError
      nil
    end

    def push_toast(ok, message)
      return unless visible?

      payload = { ok: ok, message: message.to_s }
      js = "window.AutoWallApp && window.AutoWallApp.showResult(#{JSON.generate(payload)});"
      @dialog.execute_script(js)
    rescue StandardError
      nil
    end

    def build_state_payload
      model = Sketchup.active_model
      tags = []
      sel_summary = 'Chưa có mô hình đang mở'

      if model
        tags = model.layers.map(&:name).sort
        sel = model.selection
        if sel.empty?
          sel_summary = 'Chưa chọn đối tượng nào'
        else
          edge_n = sel.grep(Sketchup::Edge).length
          face_n = sel.grep(Sketchup::Face).length
          grp_n = sel.grep(Sketchup::Group).length + sel.grep(Sketchup::ComponentInstance).length
          parts = []
          parts << "#{grp_n} Group/Comp" if grp_n > 0
          parts << "#{face_n} Mặt" if face_n > 0
          parts << "#{edge_n} Cạnh" if edge_n > 0
          sel_summary = "Đang chọn: #{parts.empty? ? "#{sel.length} đối tượng" : parts.join(', ')}"
        end
      end

      {
        settings: AutoWallVN.load_settings,
        tags: tags,
        selection_summary: sel_summary,
        theme: Sketchup.read_default(PLUGIN_ID, 'ui_theme', 'light')
      }
    end

    def register_callbacks(dlg)
      dlg.add_action_callback('ready') do |_ctx|
        push_state
      end

      dlg.add_action_callback('refresh_state') do |_ctx|
        push_state
      end

      dlg.add_action_callback('save_settings') do |_ctx, json_str|
        begin
          parsed = JSON.parse(json_str.to_s)
          AutoWallVN.save_settings(parsed)
        rescue StandardError
          nil
        end
      end

      dlg.add_action_callback('save_theme') do |_ctx, theme|
        t = (theme.to_s == 'dark') ? 'dark' : 'light'
        Sketchup.write_default(PLUGIN_ID, 'ui_theme', t)
      end

      dlg.add_action_callback('build_walls') do |_ctx, json_str|
        begin
          parsed = JSON.parse(json_str.to_s)
          opts = AutoWallVN.save_settings(parsed)
          result = AutoWallVN::WallBuilder.build(Sketchup.active_model, opts)
          push_toast(result[:ok], result[:message])
          push_state
        rescue StandardError => e
          push_toast(false, "Lỗi thực thi: #{e.message}")
        end
      end

      dlg.add_action_callback('activate_opening_tool') do |_ctx, json_str|
        begin
          if json_str && !json_str.to_s.empty?
            parsed = JSON.parse(json_str.to_s)
            AutoWallVN.save_settings(parsed)
          end
          AutoWallVN.activate_opening_tool(:door)
          push_toast(true, 'Đã bật Công Cụ Đục Cửa. Di chuột vào tường 3D để đục (Tab đổi Cửa Đi / Cửa Sổ).')
        rescue StandardError => e
          push_toast(false, "Không thể bật công cụ đục cửa: #{e.message}")
        end
      end

      dlg.add_action_callback('undo_last') do |_ctx|
        begin
          Sketchup.undo
          push_toast(true, 'Đã hoàn tác (Undo) thao tác vừa rồi.')
          push_state
        rescue StandardError => e
          push_toast(false, "Không thể hoàn tác: #{e.message}")
        end
      end

      dlg.add_action_callback('build_sample_plan') do |_ctx|
        begin
          result = AutoWallVN::SampleFloorplan.build_floorplan_1(Sketchup.active_model)
          push_toast(result[:ok], result[:message])
          push_state
        rescue StandardError => e
          push_toast(false, "Lỗi dựng mặt bằng mẫu: #{e.message}")
        end
      end
    end
  end
end
