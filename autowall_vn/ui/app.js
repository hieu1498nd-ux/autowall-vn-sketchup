(function () {
  'use strict';

  var NUMBER_FIELDS = [
    'wall_height',
    'min_thickness',
    'max_thickness',
    'lintel_height',
    'sill_height'
  ];

  var SELECT_FIELDS = [
    { id: 'wall_tag', emptyLabel: 'Tất cả nét đang chọn' },
    { id: 'door_tag', emptyLabel: 'Không lọc riêng' },
    { id: 'window_tag', emptyLabel: 'Không lọc riêng' }
  ];

  var CHECK_FIELDS = [
    'auto_detect_openings',
    'flatten_z',
    'heal_gaps',
    'cleanup_coplanar',
    'group_walls'
  ];

  var saveTimer = null;

  function byId(id) {
    return document.getElementById(id);
  }

  function callSketchUp(action, payload) {
    if (window.sketchup && typeof window.sketchup[action] === 'function') {
      if (typeof payload !== 'undefined') {
        window.sketchup[action](payload);
      } else {
        window.sketchup[action]();
      }
    }
  }

  function collectSettings() {
    var data = {};
    NUMBER_FIELDS.forEach(function (id) {
      var el = byId(id);
      data[id] = el ? parseFloat(el.value) : 0;
    });
    SELECT_FIELDS.forEach(function (item) {
      var el = byId(item.id);
      data[item.id] = el ? el.value : '';
    });
    CHECK_FIELDS.forEach(function (id) {
      var el = byId(id);
      data[id] = el ? Boolean(el.checked) : false;
    });
    return data;
  }

  function clearErrors() {
    NUMBER_FIELDS.forEach(function (id) {
      var input = byId(id);
      var err = byId('err-' + id);
      if (input) input.classList.remove('has-error');
      if (err) err.textContent = '';
    });
  }

  function setFieldError(id, msg) {
    var input = byId(id);
    var err = byId('err-' + id);
    if (input) input.classList.add('has-error');
    if (err) err.textContent = msg;
  }

  function validateForm() {
    clearErrors();
    var s = collectSettings();
    var valid = true;

    if (!isFinite(s.wall_height) || s.wall_height <= 0) {
      setFieldError('wall_height', 'Chiều cao tường phải lớn hơn 0 mm.');
      valid = false;
    }
    if (!isFinite(s.min_thickness) || s.min_thickness <= 0) {
      setFieldError('min_thickness', 'Độ dày tối thiểu phải lớn hơn 0 mm.');
      valid = false;
    }
    if (!isFinite(s.max_thickness) || s.max_thickness < s.min_thickness) {
      setFieldError('max_thickness', 'Độ dày tối đa phải >= độ dày tối thiểu.');
      valid = false;
    }
    if (!isFinite(s.lintel_height) || s.lintel_height <= 0 || s.lintel_height > s.wall_height) {
      setFieldError('lintel_height', 'Đỉnh cửa phải từ 1 mm đến chiều cao tường.');
      valid = false;
    }
    if (!isFinite(s.sill_height) || s.sill_height < 0 || s.sill_height >= s.lintel_height) {
      setFieldError('sill_height', 'Bậu cửa sổ phải >= 0 và nhỏ hơn đỉnh cửa.');
      valid = false;
    }
    return valid;
  }

  function showResult(res) {
    var banner = byId('status-banner');
    if (!banner || !res) return;

    banner.classList.remove('hidden', 'is-success', 'is-error');
    banner.classList.add(res.ok ? 'is-success' : 'is-error');
    banner.textContent = res.message || '';
  }

  function populateTagDropdown(selectId, emptyLabel, tags, selectedVal) {
    var sel = byId(selectId);
    if (!sel) return;

    var current = typeof selectedVal === 'string' ? selectedVal : sel.value;
    while (sel.firstChild) {
      sel.removeChild(sel.firstChild);
    }

    var defOpt = document.createElement('option');
    defOpt.value = '';
    defOpt.textContent = emptyLabel;
    sel.appendChild(defOpt);

    (tags || []).forEach(function (tagName) {
      var opt = document.createElement('option');
      opt.value = tagName;
      opt.textContent = tagName;
      sel.appendChild(opt);
    });

    sel.value = current || '';
    if (sel.value !== (current || '')) {
      sel.value = '';
    }
  }

  function hydrate(payload) {
    if (!payload) return;

    if (payload.theme === 'dark' || payload.theme === 'light') {
      document.documentElement.setAttribute('data-theme', payload.theme);
    }

    var selText = byId('selection-summary');
    if (selText && payload.selection_summary) {
      selText.textContent = payload.selection_summary;
    }

    var settings = payload.settings || {};
    NUMBER_FIELDS.forEach(function (id) {
      var el = byId(id);
      if (el && typeof settings[id] !== 'undefined') {
        el.value = settings[id];
      }
    });

    CHECK_FIELDS.forEach(function (id) {
      var el = byId(id);
      if (el && typeof settings[id] !== 'undefined') {
        el.checked = Boolean(settings[id]);
      }
    });

    SELECT_FIELDS.forEach(function (item) {
      populateTagDropdown(item.id, item.emptyLabel, payload.tags || [], settings[item.id]);
    });
  }

  function scheduleSave() {
    if (saveTimer) clearTimeout(saveTimer);
    saveTimer = setTimeout(function () {
      if (validateForm()) {
        callSketchUp('save_settings', JSON.stringify(collectSettings()));
      }
    }, 200);
  }

  function initEvents() {
    var form = byId('autowall-form');
    if (form) {
      form.addEventListener('input', scheduleSave);
      form.addEventListener('change', scheduleSave);
    }

    byId('btn-theme').addEventListener('click', function () {
      var cur = document.documentElement.getAttribute('data-theme') || 'light';
      var next = cur === 'light' ? 'dark' : 'light';
      document.documentElement.setAttribute('data-theme', next);
      callSketchUp('save_theme', next);
    });

    byId('btn-refresh').addEventListener('click', function () {
      callSketchUp('refresh_state');
    });

    byId('btn-build').addEventListener('click', function () {
      if (!validateForm()) {
        showResult({ ok: false, message: 'Vui lòng kiểm tra lại các thông số nhập bị lỗi.' });
        return;
      }
      callSketchUp('build_walls', JSON.stringify(collectSettings()));
    });

    byId('btn-opening-tool').addEventListener('click', function () {
      if (!validateForm()) return;
      callSketchUp('activate_opening_tool', JSON.stringify(collectSettings()));
    });

    byId('btn-undo').addEventListener('click', function () {
      callSketchUp('undo_last');
    });

    byId('btn-sample').addEventListener('click', function () {
      callSketchUp('build_sample_plan');
    });
  }

  window.AutoWallApp = {
    hydrate: hydrate,
    showResult: showResult
  };

  document.addEventListener('DOMContentLoaded', function () {
    initEvents();
    callSketchUp('ready');
  });
})();
