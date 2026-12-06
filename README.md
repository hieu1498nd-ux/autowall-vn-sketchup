# Dựng Tường Tự Động Pro (AutoWall VN)

Plugin SketchUp 2022 Pro (tương thích Ruby 2.7.x), hoạt động **100% Offline / Local**, giao diện **100% Tiếng Việt**. Chuyển đổi bản vẽ mặt bằng 2D (CAD import hoặc nét SketchUp) thành mô hình tường 3D chính xác theo kích thước gốc, hỗ trợ khoét cửa đi, cửa sổ thông minh và công cụ đục cửa tương tác trực tiếp.

## Cấu trúc thư mục chuẩn Extension

```text
autowall_vn.rb                   # File đăng ký SketchupExtension
autowall_vn/
├── main.rb                      # Khởi tạo Menu Extensions, Toolbar, Observers
├── wall_builder.rb              # Engine hình học: lọc Tag, làm phẳng Z=0, hàn khe hở 2mm, dựng tường & lanh tô
├── opening_tool.rb              # Sketchup::Tool đục cửa đi / cửa sổ tương tác + VCB
├── dialog.rb                    # Quản lý UI::HtmlDialog & giao tiếp 2 chiều
├── sample_floorplan.rb          # Dựng mẫu Mặt Bằng Tầng 1 (cao 3000mm, dày 220mm)
├── icons/                       # Icon SVG & PNG cho Toolbar
└── ui/                          # Giao diện HTML/CSS/JS 100% Offline
```

## Tính năng chính

1. **Tiền xử lý CAD chính xác:** Hỗ trợ chọn trực tiếp cạnh/mặt rời hoặc Group/Component lồng nhau; tự động áp dụng `transformation`, làm phẳng về `Z=0`, hàn khe hở `2mm`, giao cắt tại ngã ba T, ngã tư +, góc L và loại bỏ cạnh trùng.
2. **Nhận diện cặp tường song song:** Chỉ mục góc quét $O(N)$ nhận diện mọi cặp nét song song trong khoảng `[min_thickness, max_thickness]`, tự nối đầu tường và gộp mặt đáy đồng phẳng trước khi `pushpull` để không tạo vách ngăn thừa.
3. **Khoét cửa đi & cửa sổ thông minh:** Hỗ trợ lọc theo Tag riêng cho Cửa đi / Cửa sổ hoặc tự động nhận diện khoảng hở trên tường để tạo lanh tô (`2200mm`) và bậu cửa sổ (`900mm`).
4. **Công cụ Đục Cửa Tương Tác:** Di chuột hiển thị khung preview 3D (xanh dương: Cửa đi, đỏ: Cửa sổ), click để đục xuyên tường, nhấn `Tab`/`Ctrl` để chuyển loại cửa, nhập số qua thanh VCB (`2200`, `900,2200`, hoặc `r1000`), `Esc` để thoát.
5. **Hoàn tác 1 bước (`Ctrl + Z`):** Toàn bộ quá trình dựng khối nằm gọn trong một `operation`.

## Hướng dẫn đóng gói thành file `.rbz`

File `.rbz` thực chất là file `.zip` chứa trực tiếp `autowall_vn.rb` và thư mục `autowall_vn/` ở thư mục gốc của archive (không bọc thêm một thư mục cha bên ngoài).

### Cách 1: Dùng PowerShell trên Windows
```powershell
Compress-Archive -Path .\autowall_vn.rb, .\autowall_vn -DestinationPath .\autowall_vn.zip -Force
Move-Item -Path .\autowall_vn.zip -Destination .\autowall_vn.rbz -Force
```

### Cách 2: Cài đặt vào SketchUp 2022 Pro
- **Từ file `.rbz`:** Mở SketchUp 2022 → **Extensions** → **Extension Manager** → **Install Extension...** → chọn `autowall_vn.rbz`.
- **Cài đặt thủ công:** Copy `autowall_vn.rb` và thư mục `autowall_vn/` vào:
  `%APPDATA%\SketchUp\SketchUp 2022\SketchUp\Plugins\`
