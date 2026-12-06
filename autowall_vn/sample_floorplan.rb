# encoding: UTF-8
# frozen_string_literal: true

module AutoWallVN
  # Generates the 2D CAD floor plan matching "MẶT BẰNG TẦNG 1" (wall thickness 220mm, height 3000mm)
  # and runs WallBuilder to produce the 3D model.
  module SampleFloorplan
    module_function

    def build_floorplan_1(model)
      return { ok: false, message: 'Không tìm thấy mô hình SketchUp đang mở.' } if model.nil?

      started = false
      cad_group = nil

      begin
        model.start_operation('Dựng Mặt Bằng Mẫu Tầng 1', true)
        started = true

        cad_group = model.active_entities.add_group
        cad_group.name = 'CAD_MatBang_Tang1_2D'
        ents = cad_group.entities

        # Helper to draw a closed 2D CAD wall rectangle (edges only, Z=0)
        add_cad_rect = lambda do |x0_mm, y0_mm, x1_mm, y1_mm|
          p1 = Geom::Point3d.new(x0_mm.mm, y0_mm.mm, 0.0)
          p2 = Geom::Point3d.new(x1_mm.mm, y0_mm.mm, 0.0)
          p3 = Geom::Point3d.new(x1_mm.mm, y1_mm.mm, 0.0)
          p4 = Geom::Point3d.new(x0_mm.mm, y1_mm.mm, 0.0)
          ents.add_line(p1, p2)
          ents.add_line(p2, p3)
          ents.add_line(p3, p4)
          ents.add_line(p4, p1)
        end

        # Reference dimensions from MẶT BẰNG TẦNG 1 (mm):
        # X: Axis D = 0, Axis C = 4985, Axis B = 7315, Axis A = 11985
        # Left WC/vestibule outer X = -1610 (590 + 800 + 220 wall)
        # Y: Axis 2 (bottom) = 0, Axis 1 (top) = 4000
        # Wall thickness = 220 mm everywhere

        # 1. Top perimeter wall (Axis 1) & Bottom perimeter wall (Axis 2)
        add_cad_rect.call(-1610.0, 3780.0, 11985.0, 4000.0)
        add_cad_rect.call(-1610.0, 0.0, 11985.0, 220.0)

        # 2. Left exterior wall (WC & back vestibule)
        add_cad_rect.call(-1610.0, 220.0, -1390.0, 3780.0)

        # 3. WC horizontal partition (bottom edge at Y=2303, top at Y=2523 -> 1477mm top / 2523mm bottom)
        add_cad_rect.call(-1390.0, 2303.0, -110.0, 2523.0)

        # 4. Axis D partition wall (X = -110..110) with WC door (Y=2780..3580) & Double door (Y=450..1750)
        add_cad_rect.call(-110.0, 3580.0, 110.0, 3780.0)
        add_cad_rect.call(-110.0, 1750.0, 110.0, 2780.0)
        add_cad_rect.call(-110.0, 220.0, 110.0, 450.0)

        # 5. Staircase U-core walls (X = 4205..7425, total 3220mm; Y clear below = 1430mm)
        # Left & right outer stair walls (220mm)
        add_cad_rect.call(4205.0, 1430.0, 4425.0, 3780.0)
        add_cad_rect.call(7205.0, 1430.0, 7425.0, 3780.0)
        # Inner staircase cheek walls (650mm flights, 1000mm central clear well)
        add_cad_rect.call(5075.0, 1430.0, 5295.0, 3080.0)
        add_cad_rect.call(6295.0, 1430.0, 6515.0, 3080.0)

        # 6. Front exterior wall on Axis A (X = 11765..11985) with main entrance opening (Y=800..3200)
        add_cad_rect.call(11765.0, 3200.0, 11985.0, 3780.0)
        add_cad_rect.call(11765.0, 220.0, 11985.0, 800.0)

        model.selection.clear
        model.selection.add(cad_group)
        model.commit_operation
        started = false
      rescue StandardError => e
        model.abort_operation if started
        return { ok: false, message: "Lỗi tạo nét CAD mẫu: #{e.message}" }
      end

      # Build 3D walls: height 3000mm, thickness 220mm
      opts = AutoWallVN.load_settings.merge(
        'wall_height' => 3000.0,
        'min_thickness' => 180.0,
        'max_thickness' => 260.0,
        'lintel_height' => 2200.0,
        'sill_height' => 900.0,
        'auto_detect_openings' => true,
        'flatten_z' => true,
        'heal_gaps' => true,
        'cleanup_coplanar' => true,
        'group_walls' => true
      )
      AutoWallVN.save_settings(opts)

      res = AutoWallVN::WallBuilder.build(model, opts)
      if res[:ok] && model.active_view
        model.active_view.zoom_extents
      end
      res
    end
  end
end
