# encoding: UTF-8
# frozen_string_literal: true

module AutoWallVN
  # Interactive SketchUp tool for carving doors and windows directly on 3D walls or wall gaps.
  class OpeningTool
    EPS = 1.0e-4
    VK_TAB = 9
    VK_ESCAPE = 27
    VK_CONTROL = 17

    def initialize(initial_mode = :door)
      @mode = (initial_mode == :window) ? :window : :door
      @door_width_mm = 900.0
      @window_width_mm = 1200.0
      @preview = nil
      @hover_point = nil
      reload_settings
    end

    def reload_settings
      opts = AutoWallVN.load_settings
      @wall_height_mm = opts['wall_height'].to_f
      @lintel_mm = opts['lintel_height'].to_f
      @sill_mm = opts['sill_height'].to_f
      @min_thick_mm = opts['min_thickness'].to_f
      @max_thick_mm = opts['max_thickness'].to_f
    end

    def activate
      reload_settings
      @preview = nil
      update_ui_prompts
      Sketchup.active_model.active_view.invalidate
    end

    def deactivate(view)
      @preview = nil
      view.invalidate if view
    end

    def resume(view)
      reload_settings
      update_ui_prompts
      view.invalidate if view
    end

    def onCancel(_reason, view)
      @preview = nil
      view.invalidate
      Sketchup.active_model.select_tool(nil)
    end

    def enableVCB?
      true
    end

    def onMouseMove(_flags, x, y, view)
      @preview = compute_preview(x, y, view)
      view.invalidate
    end

    def onLButtonDown(_flags, x, y, view)
      @preview = compute_preview(x, y, view)
      if @preview.nil?
        UI.beep
        Sketchup.status_text = 'Hãy di chuột vào mặt đứng của tường 3D hoặc khoảng hở cửa để đục.'
        return
      end

      apply_opening(@preview)
      @preview = compute_preview(x, y, view)
      view.invalidate
    end

    def onKeyDown(key, repeat, _flags, view)
      return false if repeat && repeat > 1

      if key == VK_TAB || key == VK_CONTROL || (defined?(COPY_MODIFIER_KEY) && key == COPY_MODIFIER_KEY)
        @mode = (@mode == :door) ? :window : :door
        update_ui_prompts
        view.invalidate
        return true
      elsif key == VK_ESCAPE
        Sketchup.active_model.select_tool(nil)
        return true
      end
      false
    end

    def onUserText(text, view)
      raw = text.to_s.strip
      return if raw.empty?

      if raw =~ /\A[rwRW]\s*[:=]?\s*(\d+(?:\.\d+)?)\z/
        w = Regexp.last_match(1).to_f
        if w >= 200.0 && w <= 5000.0
          if @mode == :door
            @door_width_mm = w
          else
            @window_width_mm = w
          end
          update_ui_prompts
          view.invalidate
        else
          Sketchup.status_text = 'Chiều rộng cửa hợp lệ từ 200 mm đến 5000 mm.'
        end
        return
      end

      parts = raw.split(/[,;\s]+/).map(&:to_f).select { |v| v > 0.0 || raw.include?('0') }
      if parts.length == 2
        sill_v, lintel_v = parts[0], parts[1]
        if sill_v >= 0.0 && lintel_v > sill_v && lintel_v <= @wall_height_mm
          @sill_mm = sill_v
          @lintel_mm = lintel_v
          persist_heights
          update_ui_prompts
          view.invalidate
        else
          Sketchup.status_text = 'Giá trị bậu/đỉnh cửa không hợp lệ (0 <= bậu < đỉnh <= chiều cao tường).'
        end
      elsif parts.length == 1
        val = parts[0]
        if val > 0.0 && val <= @wall_height_mm && (@mode == :door || val > @sill_mm)
          @lintel_mm = val
          persist_heights
          update_ui_prompts
          view.invalidate
        else
          Sketchup.status_text = "Đỉnh cửa phải lớn hơn #{@mode == :window ? @sill_mm.round : 0} mm và <= #{@wall_height_mm.round} mm."
        end
      else
        Sketchup.status_text = 'Cú pháp: nhập số đỉnh cửa (VD: 2200), "900,2200" (bậu,đỉnh) hoặc "r1000" (rộng).'
      end
    end

    def draw(view)
      return unless view

      # HUD status overlay at top-left of viewport
      mode_label = (@mode == :door) ? 'CỬA ĐI' : 'CỬA SỔ'
      w_mm = current_width_mm.round
      hud = if @mode == :door
              "AutoWall VN — Chế độ: #{mode_label} | Rộng: #{w_mm}mm | Đỉnh: #{@lintel_mm.round}mm (Tab: đổi loại)"
            else
              "AutoWall VN — Chế độ: #{mode_label} | Rộng: #{w_mm}mm | Bậu: #{@sill_mm.round}mm | Đỉnh: #{@lintel_mm.round}mm"
            end
      view.draw_text(Geom::Point3d.new(18, 22, 0), hud, color: Sketchup::Color.new(23, 23, 23))

      return unless @preview

      fill_color = (@mode == :door) ? Sketchup::Color.new(37, 99, 235, 75) : Sketchup::Color.new(220, 38, 38, 75)
      line_color = (@mode == :door) ? Sketchup::Color.new(29, 78, 216, 240) : Sketchup::Color.new(185, 28, 28, 240)

      front_pts = @preview[:front_quad]
      back_pts = @preview[:back_quad]

      view.drawing_color = fill_color
      view.draw(GL_POLYGON, front_pts)
      view.draw(GL_POLYGON, back_pts) if back_pts

      view.drawing_color = line_color
      view.line_width = 2
      view.draw(GL_LINE_LOOP, front_pts)
      if back_pts
        view.draw(GL_LINE_LOOP, back_pts)
        4.times do |i|
          view.draw(GL_LINES, [front_pts[i], back_pts[i]])
        end
      end
    end

    def getExtents
      bb = Geom::BoundingBox.new
      if @preview && @preview[:front_quad]
        @preview[:front_quad].each { |p| bb.add(p) }
        @preview[:back_quad].each { |p| bb.add(p) } if @preview[:back_quad]
      end
      bb
    end

    private

    def current_width_mm
      (@mode == :door) ? @door_width_mm : @window_width_mm
    end

    def persist_heights
      opts = AutoWallVN.load_settings
      opts['lintel_height'] = @lintel_mm
      opts['sill_height'] = @sill_mm
      AutoWallVN.save_settings(opts)
      AutoWallVN.refresh_dialog_state
    end

    def update_ui_prompts
      mode_str = (@mode == :door) ? 'Cửa Đi' : 'Cửa Sổ'
      Sketchup.vcb_label = "Đỉnh #{mode_str.downcase} (mm)"
      Sketchup.vcb_value = @lintel_mm.round.to_s
      Sketchup.status_text = "[#{mode_str} | Rộng #{current_width_mm.round}mm] Nhấp vào tường để đục | Tab/Ctrl: Đổi Cửa Đi/Cửa Sổ | Nhập đỉnh cửa hoặc r<rộng> | Esc: Thoát"
    end

    def compute_preview(x, y, view)
      model = Sketchup.active_model
      return nil unless model

      ph = view.pick_helper
      ph.do_pick(x, y)
      leaf = ph.leaf_at(0)
      tr = ph.transformation_at(0)

      if leaf.is_a?(Sketchup::Face) && leaf.valid?
        world_normal = leaf.normal.transform(tr)
        return nil unless world_normal.length > EPS

        world_normal.normalize!
        if world_normal.z.abs < 0.15
          ip = view.inputpoint(x, y)
          hit_pt = ip.position
          return build_carve_preview(model, leaf, tr, world_normal, hit_pt)
        end
      end

      nil
    rescue StandardError
      nil
    end

    def build_carve_preview(model, face, tr, world_normal, hit_pt)
      # Find opposite face thickness along -world_normal
      inward = world_normal.reverse
      ray_start = hit_pt.offset(inward, 1.0.mm)
      hit = model.raytest([ray_start, inward], true)

      thickness = nil
      if hit && hit[0]
        d = hit_pt.distance(hit[0])
        if d >= [@min_thick_mm - 10.0, 40.0].max.mm && d <= (@max_thick_mm + 40.0).mm
          thickness = d
        end
      end
      thickness ||= 220.0.mm

      u_vec = Geom::Vector3d.new(0.0, 0.0, 1.0).cross(world_normal)
      return nil if u_vec.length < EPS

      u_vec.normalize!

      # Compute face horizontal & vertical extents in world space
      verts_w = face.outer_loop.vertices.map { |v| v.position.transform(tr) }
      us = verts_w.map { |p| (p - hit_pt).dot(u_vec) }
      zs = verts_w.map(&:z)
      face_z_min = zs.min
      face_z_max = zs.max

      z0 = (@mode == :window) ? face_z_min + @sill_mm.mm : face_z_min
      z1 = face_z_min + @lintel_mm.mm
      z1 = [z1, face_z_max - 10.0.mm].min
      return nil if z1 <= z0 + 50.0.mm

      half_w = current_width_mm.mm * 0.5
      u_min_face = us.min + 20.0.mm
      u_max_face = us.max - 20.0.mm
      return nil if (u_max_face - u_min_face) < 200.0.mm

      u0 = -half_w
      u1 = half_w
      if u0 < u_min_face
        shift = u_min_face - u0
        u0 += shift
        u1 += shift
      end
      if u1 > u_max_face
        shift = u1 - u_max_face
        u0 -= shift
        u1 -= shift
      end
      u0 = [u0, u_min_face].max
      u1 = [u1, u_max_face].min
      return nil if (u1 - u0) < 200.0.mm

      base_p0 = Geom::Point3d.new(hit_pt.x + u_vec.x * u0, hit_pt.y + u_vec.y * u0, z0)
      base_p1 = Geom::Point3d.new(hit_pt.x + u_vec.x * u1, hit_pt.y + u_vec.y * u1, z0)
      top_p1 = Geom::Point3d.new(base_p1.x, base_p1.y, z1)
      top_p0 = Geom::Point3d.new(base_p0.x, base_p0.y, z1)

      front_quad = [base_p0, base_p1, top_p1, top_p0]
      back_quad = front_quad.map { |p| p.offset(inward, thickness) }

      {
        type: :carve,
        face: face,
        tr: tr,
        thickness: thickness,
        front_quad: front_quad,
        back_quad: back_quad
      }
    end

    def apply_opening(prev)
      model = Sketchup.active_model
      return unless model && prev

      face = prev[:face]
      return unless face && face.valid?

      target_ents = face.parent.entities
      inv_tr = prev[:tr].inverse
      local_quad = prev[:front_quad].map { |p| p.transform(inv_tr) }

      # Convert world thickness into local pushpull distance
      scale_factor = inv_tr.xscale
      local_thick = prev[:thickness] * scale_factor

      started = false
      begin
        model.start_operation('Đục Cửa Tự Động', true)
        started = true

        new_face = target_ents.add_face(local_quad)
        if new_face && new_face.valid?
          # Ensure pushpull goes inward into the wall
          new_face.reverse! unless new_face.normal.samedirection?(face.normal)
          new_face.pushpull(-local_thick)

          # Clean up any coplanar bottom edge when door meets floor at z=0
          if @mode == :door
            WallBuilder.cleanup_coplanar_edges(target_ents)
          end
        end

        model.commit_operation
        started = false
        Sketchup.status_text = "Đã đục #{@mode == :door ? 'cửa đi' : 'cửa sổ'} thành công."
      rescue StandardError => e
        model.abort_operation if started
        UI.messagebox("Không thể đục cửa: #{e.message}")
      end
    end
  end
end
