# encoding: UTF-8
# frozen_string_literal: true

module AutoWallVN
  module WallBuilder
    EPS = 1.0e-4
    ANGLE_BUCKETS = 90
    COS_PARALLEL_TOL = Math.cos(2.0 * Math::PI / 180.0)
    GAP_HEAL_TOL_MM = 2.0

    DEFAULT_SETTINGS = {
      'wall_height' => 3300.0,
      'min_thickness' => 90.0,
      'max_thickness' => 350.0,
      'wall_tag' => '',
      'lintel_height' => 2200.0,
      'sill_height' => 900.0,
      'door_tag' => '',
      'window_tag' => '',
      'auto_detect_openings' => true,
      'flatten_z' => true,
      'heal_gaps' => true,
      'cleanup_coplanar' => true,
      'group_walls' => true
    }.freeze

    module_function

    # Normalize settings hash with defaults and numeric coercion.
    def normalize_settings(raw_opts)
      opts = DEFAULT_SETTINGS.dup
      if raw_opts.is_a?(Hash)
        raw_opts.each do |k, v|
          key = k.to_s
          next unless opts.key?(key)

          case opts[key]
          when Float
            opts[key] = v.to_f
          when TrueClass, FalseClass
            opts[key] = (v == true || v.to_s == 'true' || v.to_s == '1')
          else
            opts[key] = v.to_s.strip
          end
        end
      end
      opts
    end

    # Validate settings and return [valid_bool, error_message_or_nil].
    def validate_settings(opts)
      wh = opts['wall_height'].to_f
      min_t = opts['min_thickness'].to_f
      max_t = opts['max_thickness'].to_f
      lh = opts['lintel_height'].to_f
      sh = opts['sill_height'].to_f

      return [false, 'Chiều cao tường phải lớn hơn 0 mm.'] if wh <= 0.0
      return [false, 'Độ dày tường tối thiểu phải lớn hơn 0 mm.'] if min_t <= 0.0
      return [false, 'Độ dày tường tối đa phải lớn hơn hoặc bằng độ dày tối thiểu.'] if max_t < min_t
      return [false, 'Cao độ đỉnh cửa (lanh tô) phải lớn hơn 0 mm.'] if lh <= 0.0
      return [false, 'Cao độ đỉnh cửa không được vượt quá chiều cao tường.'] if lh > wh
      return [false, 'Chiều cao bậu cửa sổ không được nhỏ hơn 0 mm.'] if sh < 0.0
      return [false, 'Chiều cao bậu cửa sổ phải nhỏ hơn cao độ đỉnh cửa.'] if sh >= lh

      [true, nil]
    end

    # Main entry point to build 3D walls from current SketchUp selection.
    def build(model, raw_opts = {})
      return { ok: false, message: 'Không tìm thấy mô hình SketchUp đang mở.' } if model.nil?

      opts = normalize_settings(raw_opts)
      valid, err = validate_settings(opts)
      return { ok: false, message: err } unless valid

      selection = model.selection
      if selection.nil? || selection.empty?
        return { ok: false, message: 'Vui lòng chọn nét vẽ mặt bằng hoặc Group/Component CAD trước khi dựng tường.' }
      end

      active_ents = model.active_entities
      active_tr = model.edit_transform
      inv_active_tr = active_tr.inverse

      extracted = extract_geometry(selection, inv_active_tr, opts)
      if extracted[:wall_faces].empty? && extracted[:wall_segments].empty?
        return { ok: false, message: 'Không tìm thấy cạnh hoặc mặt phẳng tường phù hợp với bộ lọc Tag hiện tại.' }
      end

      started = false
      result_group = nil
      wall_face_count = 0
      opening_count = 0

      begin
        model.start_operation('Dựng Tường Tự Động', true)
        started = true

        work_group = active_ents.add_group
        work_group.name = 'Tuong_3D_AutoWall'
        work_ents = work_group.entities

        strips = []
        if !extracted[:wall_faces].empty? && extracted[:wall_segments].empty?
          wall_face_count = create_faces_from_loops(work_ents, extracted[:wall_faces])
        else
          strips = generate_wall_faces(work_ents, extracted, opts)
          wall_face_count = work_ents.grep(Sketchup::Face).length
        end

        if wall_face_count == 0
          model.abort_operation
          return {
            ok: false,
            message: 'Không nhận diện được vùng tường khép kín. Kiểm tra lại khoảng độ dày tường (Min/Max) hoặc khe hở bản vẽ.'
          }
        end

        wall_height_in = opts['wall_height'].mm
        extrude_wall_faces(work_ents, wall_height_in)

        opening_count = process_openings(work_ents, extracted, strips, opts)

        if opening_count > 0
          tr_id = Geom::Transformation.new
          work_ents.intersect_with(true, tr_id, work_ents, tr_id, true, work_ents.to_a)
        end

        if opts['cleanup_coplanar']
          cleanup_coplanar_edges(work_ents)
        end

        orient_wall_faces(work_ents, wall_height_in)

        if opts['group_walls']
          result_group = work_group
        else
          work_group.explode
        end

        model.commit_operation
        started = false

        {
          ok: true,
          message: "Dựng tường thành công (#{wall_face_count} vùng tường, #{opening_count} ô cửa).",
          wall_faces: wall_face_count,
          openings: opening_count,
          group: result_group
        }
      rescue StandardError => e
        model.abort_operation if started
        { ok: false, message: "Lỗi xử lý hình học: #{e.message}" }
      end
    end

    # Extract geometry recursively from selection into active edit coordinate space.
    def extract_geometry(selection, inv_active_tr, opts)
      wall_tag = opts['wall_tag'].to_s
      door_tag = opts['door_tag'].to_s
      window_tag = opts['window_tag'].to_s
      flatten_z = opts['flatten_z']

      wall_faces = []
      raw_wall_segments = []
      raw_door_segments = []
      raw_window_segments = []
      face_edge_ids = {}

      collect_entity = nil
      collect_entity = lambda do |ent, parent_tr, inherited_tag|
        return unless ent && ent.valid?

        own_tag = ent.layer ? ent.layer.name : ''
        eff_tag = (!own_tag.empty? && own_tag != 'Layer0' && own_tag != 'Untagged') ? own_tag : inherited_tag

        case ent
        when Sketchup::Group, Sketchup::ComponentInstance
          next_tr = parent_tr * ent.transformation
          defn = ent.respond_to?(:definition) ? ent.definition : nil
          return unless defn

          defn.entities.each do |child|
            collect_entity.call(child, next_tr, eff_tag)
          end
        when Sketchup::Face
          if tag_matches?(eff_tag, own_tag, wall_tag)
            outer_pts = ent.outer_loop.vertices.map { |v| transform_pt(v.position, parent_tr, flatten_z) }
            inner_pts = ent.loops.reject(&:outer?).map do |lp|
              lp.vertices.map { |v| transform_pt(v.position, parent_tr, flatten_z) }
            end
            wall_faces << { outer: outer_pts, inners: inner_pts }
            ent.edges.each { |ed| face_edge_ids[ed.entityID] = true }
          end
        when Sketchup::Edge
          p1 = transform_pt(ent.start.position, parent_tr, flatten_z)
          p2 = transform_pt(ent.end.position, parent_tr, flatten_z)
          return if p1.distance(p2) < EPS

          if !door_tag.empty? && tag_matches?(eff_tag, own_tag, door_tag)
            raw_door_segments << [p1, p2]
          elsif !window_tag.empty? && tag_matches?(eff_tag, own_tag, window_tag)
            raw_window_segments << [p1, p2]
          elsif !face_edge_ids.key?(ent.entityID) && tag_matches?(eff_tag, own_tag, wall_tag)
            raw_wall_segments << [p1, p2]
          end
        end
      end

      # Pass 1: collect faces and containers first so face_edge_ids is populated.
      selection.each do |ent|
        next if ent.is_a?(Sketchup::Edge)
        collect_entity.call(ent, inv_active_tr, '')
      end

      # Pass 2: collect top-level loose edges from selection.
      selection.each do |ent|
        next unless ent.is_a?(Sketchup::Edge)
        collect_entity.call(ent, inv_active_tr, '')
      end

      wall_segments = deduplicate_segments(raw_wall_segments)
      if opts['heal_gaps'] && !wall_segments.empty?
        wall_segments = heal_segment_gaps(wall_segments, GAP_HEAL_TOL_MM.mm)
      end

      {
        wall_faces: wall_faces,
        wall_segments: wall_segments,
        door_segments: deduplicate_segments(raw_door_segments),
        window_segments: deduplicate_segments(raw_window_segments)
      }
    end

    def tag_matches?(eff_tag, own_tag, filter_tag)
      return true if filter_tag.nil? || filter_tag.empty?
      own_tag == filter_tag || eff_tag == filter_tag
    end

    def transform_pt(pt, tr, flatten_z)
      p = pt.transform(tr)
      flatten_z ? Geom::Point3d.new(p.x, p.y, 0.0) : p
    end

    def point_key(pt, scale = 1000.0)
      "#{(pt.x * scale).round}:#{(pt.y * scale).round}:#{(pt.z * scale).round}"
    end

    def deduplicate_segments(segments)
      seen = {}
      result = []
      segments.each do |p1, p2|
        next if p1.distance(p2) < EPS

        k1 = point_key(p1)
        k2 = point_key(p2)
        next if k1 == k2

        pair_key = k1 < k2 ? "#{k1}|#{k2}" : "#{k2}|#{k1}"
        next if seen.key?(pair_key)

        seen[pair_key] = true
        result << [p1, p2]
      end
      result
    end

    # Snap nearby segment endpoints within tol using O(N) 2D spatial grid clustering.
    def heal_segment_gaps(segments, tol)
      return segments if segments.empty? || tol <= EPS

      cell = tol
      grid = Hash.new { |h, k| h[k] = [] }
      pts = []

      segments.each do |p1, p2|
        pts << p1
        pts << p2
      end

      clusters = []
      pts.each do |pt|
        gx = (pt.x / cell).floor
        gy = (pt.y / cell).floor
        matched_idx = nil

        (-1..1).each do |dx|
          (-1..1).each do |dy|
            bucket = grid["#{gx + dx}:#{gy + dy}"]
            bucket.each do |c_idx|
              if pt.distance(clusters[c_idx][:pt]) <= tol
                matched_idx = c_idx
                break
              end
            end
            break if matched_idx
          end
          break if matched_idx
        end

        if matched_idx.nil?
          c_idx = clusters.length
          clusters << { pt: pt, count: 1 }
          grid["#{gx}:#{gy}"] << c_idx
        end
      end

      map_pt = lambda do |pt|
        gx = (pt.x / cell).floor
        gy = (pt.y / cell).floor
        (-1..1).each do |dx|
          (-1..1).each do |dy|
            grid["#{gx + dx}:#{gy + dy}"].each do |c_idx|
              c_pt = clusters[c_idx][:pt]
              return c_pt if pt.distance(c_pt) <= tol
            end
          end
        end
        pt
      end

      healed = []
      segments.each do |p1, p2|
        np1 = map_pt.call(p1)
        np2 = map_pt.call(p2)
        next if np1.distance(np2) < EPS

        healed << [np1, np2]
      end
      deduplicate_segments(healed)
    end

    def create_faces_from_loops(work_ents, wall_faces)
      count = 0
      wall_faces.each do |wf|
        next if wf[:outer].length < 3

        begin
          face = work_ents.add_face(wf[:outer])
          next unless face && face.valid?

          wf[:inners].each do |inner_pts|
            next if inner_pts.length < 3

            inner_face = work_ents.add_face(inner_pts)
            inner_face.erase! if inner_face && inner_face.valid? && inner_face != face
          end
          count += 1
        rescue StandardError
          next
        end
      end
      count
    end

    # Detect parallel wall strips, split intersections, build faces, and keep only wall regions.
    def generate_wall_faces(work_ents, extracted, opts)
      min_t = opts['min_thickness'].mm
      max_t = opts['max_thickness'].mm
      segments = extracted[:wall_segments]

      # Also draw any pre-selected faces first.
      create_faces_from_loops(work_ents, extracted[:wall_faces]) unless extracted[:wall_faces].empty?

      strips, cap_segments = detect_parallel_strips(segments, min_t, max_t)
      return strips if strips.empty? && extracted[:wall_faces].empty?

      # Add CAD edges and end-cap edges into work_ents.
      segments.each do |p1, p2|
        safe_add_line(work_ents, p1, p2)
      end
      cap_segments.each do |p1, p2|
        safe_add_line(work_ents, p1, p2)
      end

      # Intersect all edges at L, T, + and thick-meets-thin junctions.
      all_edges = work_ents.grep(Sketchup::Edge)
      unless all_edges.empty?
        tr_id = Geom::Transformation.new
        work_ents.intersect_with(true, tr_id, work_ents, tr_id, true, all_edges)
      end

      # Generate faces from closed edge loops.
      work_ents.grep(Sketchup::Edge).each do |edge|
        next unless edge.valid?
        edge.find_faces
      end

      # Keep only faces belonging to wall strips or pre-existing wall faces.
      pre_face_pts = extracted[:wall_faces].map { |wf| polygon_centroid(wf[:outer]) }.compact
      keep_faces = []
      drop_faces = []

      work_ents.grep(Sketchup::Face).each do |face|
        next unless face.valid?

        if wall_face?(face, strips, pre_face_pts, max_t)
          keep_faces << face
        else
          drop_faces << face
        end
      end

      drop_faces.each do |face|
        face.erase! if face.valid?
      end

      # Remove orphan edges that do not bound any kept face.
      work_ents.grep(Sketchup::Edge).each do |edge|
        next unless edge.valid?
        edge.erase! if edge.faces.empty?
      end

      # Merge adjacent coplanar Z=0 wall faces before pushpull to eliminate internal divider walls.
      merge_coplanar_base_faces(work_ents)

      strips
    end

    def safe_add_line(ents, p1, p2)
      return nil if p1.distance(p2) < EPS
      ents.add_line(p1, p2)
    rescue StandardError
      nil
    end

    # O(N) angle-bucketed parallel segment pairing.
    def detect_parallel_strips(segments, min_t, max_t)
      seg_infos = []
      buckets = Array.new(ANGLE_BUCKETS) { [] }

      segments.each_with_index do |(p1, p2), idx|
        dx = p2.x - p1.x
        dy = p2.y - p1.y
        len = Math.hypot(dx, dy)
        next if len < EPS

        ux = dx / len
        uy = dy / len
        # Canonicalize direction to [0, pi)
        if uy < -EPS || (uy.abs <= EPS && ux < 0.0)
          ux = -ux
          uy = -uy
        end

        angle = Math.atan2(uy, ux)
        angle += Math::PI if angle < 0.0
        bucket = ((angle / Math::PI) * ANGLE_BUCKETS).floor % ANGLE_BUCKETS

        info = {
          idx: idx,
          p1: p1,
          p2: p2,
          ux: ux,
          uy: uy,
          nx: -uy,
          ny: ux,
          len: len,
          min_x: [p1.x, p2.x].min,
          max_x: [p1.x, p2.x].max,
          min_y: [p1.y, p2.y].min,
          max_y: [p1.y, p2.y].max
        }
        seg_infos << info
        buckets[bucket] << info
      end

      strips = []
      cap_segments = []
      pad = max_t + 10.0.mm
      t_min_tol = [min_t - 0.5.mm, EPS].max
      t_max_tol = max_t + 0.5.mm
      min_overlap = 5.0.mm

      seg_infos.each_with_index do |a, i|
        angle = Math.atan2(a[:uy], a[:ux])
        angle += Math::PI if angle < 0.0
        b_idx = ((angle / Math::PI) * ANGLE_BUCKETS).floor % ANGLE_BUCKETS

        [-1, 0, 1].each do |offset|
          cand_bucket = buckets[(b_idx + offset) % ANGLE_BUCKETS]
          cand_bucket.each do |b|
            next if b[:idx] <= a[:idx]
            next if b[:max_x] < a[:min_x] - pad || b[:min_x] > a[:max_x] + pad
            next if b[:max_y] < a[:min_y] - pad || b[:min_y] > a[:max_y] + pad

            dot = (a[:ux] * b[:ux]) + (a[:uy] * b[:uy])
            next if dot.abs < COS_PARALLEL_TOL

            # Perpendicular distance from b.p1 to line a
            vx = b[:p1].x - a[:p1].x
            vy = b[:p1].y - a[:p1].y
            signed_dist = (vx * a[:nx]) + (vy * a[:ny])
            perp_dist = signed_dist.abs
            next if perp_dist < t_min_tol || perp_dist > t_max_tol

            # Project both segments onto unit vector u_a
            a0 = 0.0
            a1 = (a[:p2].x - a[:p1].x) * a[:ux] + (a[:p2].y - a[:p1].y) * a[:uy]
            a_min, a_max = a0 < a1 ? [a0, a1] : [a1, a0]

            b0 = (b[:p1].x - a[:p1].x) * a[:ux] + (b[:p1].y - a[:p1].y) * a[:uy]
            b1 = (b[:p2].x - a[:p1].x) * a[:ux] + (b[:p2].y - a[:p1].y) * a[:uy]
            b_min, b_max = b0 < b1 ? [b0, b1] : [b1, b0]

            ov_min = [a_min, b_min].max
            ov_max = [a_max, b_max].min
            next if (ov_max - ov_min) <= min_overlap

            # Extend classification envelope for L-corner miters where one side stops at inner corner
            ext_min = ov_min
            ext_max = ov_max
            diff_start = (a_min - b_min).abs
            diff_end = (a_max - b_max).abs
            ext_min = [a_min, b_min].min if diff_start <= (max_t + 5.0.mm)
            ext_max = [a_max, b_max].max if diff_end <= (max_t + 5.0.mm)

            # Endpoints on line a and line b at overlap bounds
            a_pt0 = Geom::Point3d.new(a[:p1].x + a[:ux] * ov_min, a[:p1].y + a[:uy] * ov_min, 0.0)
            a_pt1 = Geom::Point3d.new(a[:p1].x + a[:ux] * ov_max, a[:p1].y + a[:uy] * ov_max, 0.0)
            b_pt0 = Geom::Point3d.new(
              a_pt0.x + a[:nx] * signed_dist,
              a_pt0.y + a[:ny] * signed_dist,
              0.0
            )
            b_pt1 = Geom::Point3d.new(
              a_pt1.x + a[:nx] * signed_dist,
              a_pt1.y + a[:ny] * signed_dist,
              0.0
            )

            cap_segments << [a_pt0, b_pt0]
            cap_segments << [a_pt1, b_pt1]

            strips << {
              origin: a[:p1],
              ux: a[:ux],
              uy: a[:uy],
              nx: a[:nx],
              ny: a[:ny],
              signed_dist: signed_dist,
              thickness: perp_dist,
              ov_min: ov_min,
              ov_max: ov_max,
              ext_min: ext_min,
              ext_max: ext_max,
              min_x: [a_pt0.x, a_pt1.x, b_pt0.x, b_pt1.x].min - max_t,
              max_x: [a_pt0.x, a_pt1.x, b_pt0.x, b_pt1.x].max + max_t,
              min_y: [a_pt0.y, a_pt1.y, b_pt0.y, b_pt1.y].min - max_t,
              max_y: [a_pt0.y, a_pt1.y, b_pt0.y, b_pt1.y].max + max_t
            }
          end
        end
      end

      [strips, deduplicate_segments(cap_segments)]
    end

    def polygon_centroid(pts)
      return nil if pts.nil? || pts.empty?

      sx = 0.0
      sy = 0.0
      sz = 0.0
      pts.each do |p|
        sx += p.x
        sy += p.y
        sz += p.z
      end
      n = pts.length.to_f
      Geom::Point3d.new(sx / n, sy / n, sz / n)
    end

    # Find a guaranteed interior point on a planar face.
    def interior_sample_point(face)
      center = face.bounds.center
      res = face.classify_point(center)
      return center if res == Sketchup::Face::PointInside

      # Fallback: step slightly inward from midpoint of longest outer edge
      best_edge = face.outer_loop.edges.max_by(&:length)
      return center unless best_edge

      mid = best_edge.start.position.linear_combination(0.5, best_edge.end.position, 0.5)
      edge_dir = best_edge.line[1]
      inward = face.normal.cross(edge_dir)
      if inward.length > EPS
        inward.normalize!
        step = [best_edge.length * 0.1, 5.0.mm].min
        [step, -step].each do |d|
          cand = mid.offset(inward, d)
          return cand if face.classify_point(cand) == Sketchup::Face::PointInside
        end
      end
      center
    end

    def wall_face?(face, strips, pre_face_pts, max_t)
      perim = face.outer_loop.edges.sum(&:length)
      return false if perim <= EPS

      # Hydraulic thickness check: for any wall network of thickness t, 2*Area/Perimeter <= ~1.35 * max_t
      hydraulic_t = (2.0 * face.area) / perim
      return false if hydraulic_t > (max_t * 1.35)

      pt = interior_sample_point(face)
      pre_face_pts.each do |pf_pt|
        return true if face.classify_point(pf_pt) == Sketchup::Face::PointInside
      end

      point_in_any_strip?(pt, strips)
    end

    def point_in_any_strip?(pt, strips)
      tol = 1.0.mm
      strips.each do |s|
        next if pt.x < s[:min_x] || pt.x > s[:max_x]
        next if pt.y < s[:min_y] || pt.y > s[:max_y]

        dx = pt.x - s[:origin].x
        dy = pt.y - s[:origin].y
        u = (dx * s[:ux]) + (dy * s[:uy])
        v = (dx * s[:nx]) + (dy * s[:ny])

        v_min = [0.0, s[:signed_dist]].min - tol
        v_max = [0.0, s[:signed_dist]].max + tol
        next if v < v_min || v > v_max

        if u >= (s[:ext_min] - tol) && u <= (s[:ext_max] + tol)
          return true
        end
      end
      false
    end

    def merge_coplanar_base_faces(work_ents)
      edges_to_erase = []
      work_ents.grep(Sketchup::Edge).each do |edge|
        next unless edge.valid?
        faces = edge.faces
        next unless faces.length == 2

        f1, f2 = faces[0], faces[1]
        next unless f1.valid? && f2.valid?
        next unless f1.normal.z.abs > 0.99 && f2.normal.z.abs > 0.99

        edges_to_erase << edge
      end

      edges_to_erase.each do |edge|
        edge.erase! if edge.valid?
      end
    end

    def extrude_wall_faces(work_ents, wall_height_in)
      faces = work_ents.grep(Sketchup::Face).select(&:valid?)
      faces.each do |face|
        next unless face.valid?

        face.reverse! if face.normal.z < 0.0
        face.pushpull(wall_height_in)
      end
    end

    # Process door & window openings from explicit tags and/or wall gap auto-detection.
    def process_openings(work_ents, extracted, strips, opts)
      wall_h = opts['wall_height'].mm
      lintel_h = opts['lintel_height'].mm
      sill_h = opts['sill_height'].mm
      min_t = opts['min_thickness'].mm
      max_t = opts['max_thickness'].mm

      openings_built = 0
      handled_gap_centers = []

      # 1. Explicit Door Tag segments
      unless extracted[:door_segments].empty?
        clusters = cluster_opening_segments(extracted[:door_segments], max_t)
        clusters.each do |box|
          if apply_opening_box(work_ents, box, strips, :door, wall_h, lintel_h, sill_h, min_t, max_t)
            openings_built += 1
            handled_gap_centers << box[:center]
          end
        end
      end

      # 2. Explicit Window Tag segments
      unless extracted[:window_segments].empty?
        clusters = cluster_opening_segments(extracted[:window_segments], max_t)
        clusters.each do |box|
          if apply_opening_box(work_ents, box, strips, :window, wall_h, lintel_h, sill_h, min_t, max_t)
            openings_built += 1
            handled_gap_centers << box[:center]
          end
        end
      end

      # 3. Auto-detect wall gaps (opposing collinear wall end-caps)
      if opts['auto_detect_openings'] && !strips.empty? && lintel_h < wall_h - EPS
        gaps = detect_wall_gaps(work_ents, strips, wall_h)
        gaps.each do |gap|
          next if handled_gap_centers.any? { |c| c.distance(gap[:center]) < 200.0.mm }

          if create_prism(work_ents, gap[:corners], lintel_h, wall_h)
            openings_built += 1
          end
        end
      end

      openings_built
    end

    def cluster_opening_segments(segments, max_t)
      return [] if segments.empty?

      tol = [max_t * 0.8, 120.0.mm].max
      adj = Array.new(segments.length) { [] }

      segments.each_with_index do |(a1, a2), i|
        ax_min = [a1.x, a2.x].min - tol
        ax_max = [a1.x, a2.x].max + tol
        ay_min = [a1.y, a2.y].min - tol
        ay_max = [a1.y, a2.y].max + tol

        ((i + 1)...segments.length).each do |j|
          b1, b2 = segments[j]
          next if [b1.x, b2.x].max < ax_min || [b1.x, b2.x].min > ax_max
          next if [b1.y, b2.y].max < ay_min || [b1.y, b2.y].min > ay_max

          if [a1.distance(b1), a1.distance(b2), a2.distance(b1), a2.distance(b2)].min <= tol
            adj[i] << j
            adj[j] << i
          end
        end
      end

      visited = Array.new(segments.length, false)
      boxes = []
      segments.each_index do |start_idx|
        next if visited[start_idx]

        queue = [start_idx]
        visited[start_idx] = true
        pts = []
        until queue.empty?
          cur = queue.shift
          pts << segments[cur][0]
          pts << segments[cur][1]
          adj[cur].each do |nxt|
            next if visited[nxt]

            visited[nxt] = true
            queue << nxt
          end
        end

        xs = pts.map(&:x)
        ys = pts.map(&:y)
        min_x, max_x = xs.min, xs.max
        min_y, max_y = ys.min, ys.max
        next if (max_x - min_x) < 100.0.mm && (max_y - min_y) < 100.0.mm

        center = Geom::Point3d.new((min_x + max_x) * 0.5, (min_y + max_y) * 0.5, 0.0)
        boxes << {
          min_x: min_x,
          max_x: max_x,
          min_y: min_y,
          max_y: max_y,
          center: center
        }
      end
      boxes
    end

    def apply_opening_box(work_ents, box, strips, mode, wall_h, lintel_h, sill_h, min_t, max_t)
      c = box[:center]
      best_strip = nil
      best_dist = Float::INFINITY

      strips.each do |s|
        dx = c.x - s[:origin].x
        dy = c.y - s[:origin].y
        u = (dx * s[:ux]) + (dy * s[:uy])
        next if u < s[:ext_min] - 500.0.mm || u > s[:ext_max] + 500.0.mm

        v = (dx * s[:nx]) + (dy * s[:ny])
        v_mid = s[:signed_dist] * 0.5
        d = (v - v_mid).abs
        if d < best_dist && d <= max_t * 1.5
          best_dist = d
          best_strip = s
        end
      end

      return false unless best_strip

      ux = best_strip[:ux]
      uy = best_strip[:uy]
      nx = best_strip[:nx]
      ny = best_strip[:ny]
      sd = best_strip[:signed_dist]

      # Project box corners onto wall strip axis u
      box_corners = [
        Geom::Point3d.new(box[:min_x], box[:min_y], 0.0),
        Geom::Point3d.new(box[:max_x], box[:min_y], 0.0),
        Geom::Point3d.new(box[:max_x], box[:max_y], 0.0),
        Geom::Point3d.new(box[:min_x], box[:max_y], 0.0)
      ]
      us = box_corners.map { |p| (p.x - best_strip[:origin].x) * ux + (p.y - best_strip[:origin].y) * uy }
      u0 = us.min
      u1 = us.max
      return false if (u1 - u0) < 200.0.mm

      p_a0 = Geom::Point3d.new(best_strip[:origin].x + ux * u0, best_strip[:origin].y + uy * u0, 0.0)
      p_a1 = Geom::Point3d.new(best_strip[:origin].x + ux * u1, best_strip[:origin].y + uy * u1, 0.0)
      p_b1 = Geom::Point3d.new(p_a1.x + nx * sd, p_a1.y + ny * sd, 0.0)
      p_b0 = Geom::Point3d.new(p_a0.x + nx * sd, p_a0.y + ny * sd, 0.0)
      quad = [p_a0, p_a1, p_b1, p_b0]

      # Check if solid wall already exists across midpoint (carve hole) vs gap (add lintel/sill)
      mid_pt = Geom::Point3d.new((p_a0.x + p_b1.x) * 0.5, (p_a0.y + p_b1.y) * 0.5, wall_h * 0.5)
      if point_inside_solid_wall?(work_ents, mid_pt)
        cut_z0 = (mode == :window) ? sill_h : 0.0
        cut_z1 = lintel_h
        carve_opening_prism(work_ents, quad, cut_z0, cut_z1)
      else
        create_prism(work_ents, quad, lintel_h, wall_h) if lintel_h < wall_h - EPS
        if mode == :window && sill_h > EPS
          create_prism(work_ents, quad, 0.0, sill_h)
        end
      end
      true
    end

    def point_inside_solid_wall?(work_ents, pt)
      hits = 0
      ray = [pt, Geom::Vector3d.new(1.0, 0.37, 0.13).normalize]
      work_ents.grep(Sketchup::Face).each do |f|
        next unless f.valid?

        hit = Geom.intersect_line_plane(ray, f.plane)
        next unless hit

        vec = hit - pt
        next if vec.length < EPS || vec.dot(ray[1]) <= 0.0

        res = f.classify_point(hit)
        hits += 1 if res == Sketchup::Face::PointInside
      end
      hits.odd?
    end

    # Detect opposing wall end-cap pairs along the same wall axis across clear door gaps.
    def detect_wall_gaps(work_ents, strips, wall_h)
      gaps = []
      seen_pairs = {}
      min_gap = 550.0.mm
      max_gap = 3600.0.mm

      strips.each_with_index do |a, i|
        ((i + 1)...strips.length).each do |j|
          b = strips[j]
          dot = (a[:ux] * b[:ux]) + (a[:uy] * b[:uy])
          next if dot.abs < COS_PARALLEL_TOL
          next if (a[:thickness] - b[:thickness]).abs > 20.0.mm

          # Check lateral alignment of centerline in frame of strip a
          a_mid_v = a[:signed_dist] * 0.5
          b_mid_x = b[:origin].x + b[:ux] * ((b[:ov_min] + b[:ov_max]) * 0.5) + b[:nx] * (b[:signed_dist] * 0.5)
          b_mid_y = b[:origin].y + b[:uy] * ((b[:ov_min] + b[:ov_max]) * 0.5) + b[:ny] * (b[:signed_dist] * 0.5)
          b_mid_v = (b_mid_x - a[:origin].x) * a[:nx] + (b_mid_y - a[:origin].y) * a[:ny]
          next if (b_mid_v - a_mid_v).abs > 15.0.mm

          # Project strip b's overlap interval onto strip a's u axis
          bu0 = (b[:origin].x + b[:ux] * b[:ov_min] - a[:origin].x) * a[:ux] +
                (b[:origin].y + b[:uy] * b[:ov_min] - a[:origin].y) * a[:uy]
          bu1 = (b[:origin].x + b[:ux] * b[:ov_max] - a[:origin].x) * a[:ux] +
                (b[:origin].y + b[:uy] * b[:ov_max] - a[:origin].y) * a[:uy]
          b_u_min, b_u_max = bu0 < bu1 ? [bu0, bu1] : [bu1, bu0]

          gap_u0 = nil
          gap_u1 = nil
          if b_u_min > a[:ov_max]
            gap_u0 = a[:ov_max]
            gap_u1 = b_u_min
          elsif a[:ov_min] > b_u_max
            gap_u0 = b_u_max
            gap_u1 = a[:ov_min]
          else
            next
          end

          gap_w = gap_u1 - gap_u0
          next if gap_w < min_gap || gap_w > max_gap

          p_a0 = Geom::Point3d.new(a[:origin].x + a[:ux] * gap_u0, a[:origin].y + a[:uy] * gap_u0, 0.0)
          p_a1 = Geom::Point3d.new(a[:origin].x + a[:ux] * gap_u1, a[:origin].y + a[:uy] * gap_u1, 0.0)
          p_b1 = Geom::Point3d.new(p_a1.x + a[:nx] * a[:signed_dist], p_a1.y + a[:ny] * a[:signed_dist], 0.0)
          p_b0 = Geom::Point3d.new(p_a0.x + a[:nx] * a[:signed_dist], p_a0.y + a[:ny] * a[:signed_dist], 0.0)

          mid = Geom::Point3d.new((p_a0.x + p_b1.x) * 0.5, (p_a0.y + p_b1.y) * 0.5, 0.0)
          next if point_in_any_strip?(mid, strips)
          next if point_inside_solid_wall?(work_ents, Geom::Point3d.new(mid.x, mid.y, wall_h * 0.5))

          key = point_key(mid, 100.0)
          next if seen_pairs.key?(key)

          seen_pairs[key] = true
          gaps << {
            center: mid,
            corners: [p_a0, p_a1, p_b1, p_b0]
          }
        end
      end

      gaps
    end

    def create_prism(work_ents, quad, z0, z1)
      return false if (z1 - z0).abs < EPS

      pts = quad.map { |p| Geom::Point3d.new(p.x, p.y, z0) }
      face = work_ents.add_face(pts)
      return false unless face && face.valid?

      face.reverse! if face.normal.z < 0.0
      face.pushpull(z1 - z0)
      true
    rescue StandardError
      false
    end

    def carve_opening_prism(work_ents, quad, z0, z1)
      return false if (z1 - z0).abs < EPS

      temp_grp = work_ents.add_group
      pts = quad.map { |p| Geom::Point3d.new(p.x, p.y, z0) }
      face = temp_grp.entities.add_face(pts)
      return false unless face && face.valid?

      face.reverse! if face.normal.z < 0.0
      face.pushpull(z1 - z0)

      tr_id = Geom::Transformation.new
      temp_ents = temp_grp.entities.to_a
      work_ents.intersect_with(true, tr_id, work_ents, tr_id, true, temp_ents)
      temp_grp.erase!

      # Erase faces that lie strictly inside the carved opening volume
      min_x = quad.map(&:x).min - 0.5.mm
      max_x = quad.map(&:x).max + 0.5.mm
      min_y = quad.map(&:y).min - 0.5.mm
      max_y = quad.map(&:y).max + 0.5.mm

      work_ents.grep(Sketchup::Face).each do |f|
        next unless f.valid?

        c = f.bounds.center
        next if c.z <= z0 + EPS || c.z >= z1 - EPS
        next if c.x < min_x || c.x > max_x || c.y < min_y || c.y > max_y

        f.erase! if f.normal.z.abs > 0.99
      end
      true
    rescue StandardError
      false
    end

    # Remove edges shared by exactly 2 coplanar faces with matching normal direction.
    def cleanup_coplanar_edges(work_ents)
      changed = true
      passes = 0
      while changed && passes < 4
        changed = false
        passes += 1
        edges = work_ents.grep(Sketchup::Edge).select(&:valid?)
        edges.each do |edge|
          next unless edge.valid?

          faces = edge.faces
          next unless faces.length == 2

          f1, f2 = faces[0], faces[1]
          next unless f1.valid? && f2.valid?
          next unless f1.normal.samedirection?(f2.normal)
          next unless f1.material == f2.material && f1.back_material == f2.back_material

          edge.erase!
          changed = true
        end
      end
    end

    # Ensure all exterior wall faces point outward (Front Face = white).
    def orient_wall_faces(work_ents, wall_height_in)
      top_faces = []
      work_ents.grep(Sketchup::Face).each do |face|
        next unless face.valid?

        if face.normal.z.abs > 0.99
          if (face.bounds.center.z - wall_height_in).abs < 1.0.mm
            face.reverse! if face.normal.z < 0.0
            top_faces << face
          elsif face.bounds.center.z.abs < 1.0.mm
            face.reverse! if face.normal.z > 0.0
          end
        end
      end

      top_faces.each do |tf|
        tf.orient_faces if tf.valid?
      end

      # Verify vertical faces via ray parity check inside work_ents
      all_faces = work_ents.grep(Sketchup::Face).select(&:valid?)
      all_faces.each do |face|
        next unless face.valid?
        next if face.normal.z.abs > 0.95

        pt = interior_sample_point(face)
        test_pt = pt.offset(face.normal, 0.5.mm)
        hits = 0
        ray = [test_pt, Geom::Vector3d.new(face.normal.x, face.normal.y, 0.17).normalize]
        all_faces.each do |other|
          next if other == face || !other.valid?

          hit = Geom.intersect_line_plane(ray, other.plane)
          next unless hit

          vec = hit - test_pt
          next if vec.length < EPS || vec.dot(ray[1]) <= 0.0

          hits += 1 if other.classify_point(hit) == Sketchup::Face::PointInside
        end
        face.reverse! if hits.odd?
      end
    end
  end
end
