class ProvinceStats {
  final String provinceName;
  final double distanceKm;
  final double traveledKm;
  final int tripCount;
  final int waypointCount;
  final int rank;

  ProvinceStats({
    required this.provinceName,
    required this.distanceKm,
    double? traveledKm,
    required this.tripCount,
    required this.waypointCount,
    this.rank = 0,
  }) : traveledKm = traveledKm ?? distanceKm;

  String get tierName {
    final effectiveKm = distanceKm > 0 ? distanceKm : traveledKm;
    if (effectiveKm > 100) return 'Khám Phá Toàn Diện';
    if (effectiveKm > 40) return 'Khám Phá Sâu';
    if (effectiveKm > 10) return 'Đã Ghé Thăm';
    return 'Mới Đặt Chân';
  }
}

class VietnamProvinces {
  /// Tổng số đơn vị hành chính cấp tỉnh Việt Nam theo Nghị quyết 202/2025/QH15
  /// (6 thành phố trực thuộc Trung ương + 28 tỉnh = 34 tỉnh/thành phố, áp dụng từ 01/07/2025).
  static const int totalProvinces = 34;

  static const List<String> allProvinces = [
    // 6 Thành phố trực thuộc Trung ương
    'Hà Nội',
    'TP. Hồ Chí Minh',
    'Hải Phòng',
    'Đà Nẵng',
    'Cần Thơ',
    'TP. Huế',
    // 28 Tỉnh
    'An Giang',
    'Bắc Ninh',
    'Cà Mau',
    'Cao Bằng',
    'Đắk Lắk',
    'Điện Biên',
    'Đồng Nai',
    'Đồng Tháp',
    'Gia Lai',
    'Hà Tĩnh',
    'Hưng Yên',
    'Khánh Hoà',
    'Lai Châu',
    'Lâm Đồng',
    'Lạng Sơn',
    'Lào Cai',
    'Nghệ An',
    'Ninh Bình',
    'Phú Thọ',
    'Quảng Ngãi',
    'Quảng Ninh',
    'Quảng Trị',
    'Sơn La',
    'Tây Ninh',
    'Thái Nguyên',
    'Thanh Hoá',
    'Tuyên Quang',
    'Vĩnh Long',
  ];

  /// Ánh xạ tên tỉnh cũ (trước 01/07/2025) hoặc biến thể chính tả về đúng 1 trong 34 tỉnh/thành mới.
  static const Map<String, String> formerToMergedProvince = {
    'Hà Giang': 'Tuyên Quang',
    'Yên Bái': 'Lào Cai',
    'Bắc Kạn': 'Thái Nguyên',
    'Bắc Cạn': 'Thái Nguyên',
    'Vĩnh Phúc': 'Phú Thọ',
    'Hoà Bình': 'Phú Thọ',
    'Hòa Bình': 'Phú Thọ',
    'Bắc Giang': 'Bắc Ninh',
    'Thái Bình': 'Hưng Yên',
    'Hải Dương': 'Hải Phòng',
    'Hà Nam': 'Ninh Bình',
    'Nam Định': 'Ninh Bình',
    'Quảng Bình': 'Quảng Trị',
    'Quảng Nam': 'Đà Nẵng',
    'Kon Tum': 'Quảng Ngãi',
    'Bình Định': 'Gia Lai',
    'Phú Yên': 'Đắk Lắk',
    'Ninh Thuận': 'Khánh Hoà',
    'Khánh Hòa': 'Khánh Hoà',
    'Đắk Nông': 'Lâm Đồng',
    'Đăk Nông': 'Lâm Đồng',
    'Bình Thuận': 'Lâm Đồng',
    'Bình Dương': 'TP. Hồ Chí Minh',
    'Bà Rịa - Vũng Tàu': 'TP. Hồ Chí Minh',
    'Bà Rịa – Vũng Tàu': 'TP. Hồ Chí Minh',
    'Bình Phước': 'Đồng Nai',
    'Long An': 'Tây Ninh',
    'Tiền Giang': 'Đồng Tháp',
    'Bến Tre': 'Vĩnh Long',
    'Trà Vinh': 'Vĩnh Long',
    'Hậu Giang': 'Cần Thơ',
    'Sóc Trăng': 'Cần Thơ',
    'Kiên Giang': 'An Giang',
    'Bạc Liêu': 'Cà Mau',
    'Thừa Thiên Huế': 'TP. Huế',
    'Thừa Thiên - Huế': 'TP. Huế',
    'Thanh Hóa': 'Thanh Hoá',
  };

  /// Danh sách các địa phương hợp nhất của 23 tỉnh/thành sáp nhập (phục vụ hiển thị & tìm kiếm tên cũ).
  static const Map<String, List<String>> mergedComponents = {
    'Tuyên Quang': ['Tuyên Quang', 'Hà Giang'],
    'Lào Cai': ['Lào Cai', 'Yên Bái'],
    'Thái Nguyên': ['Thái Nguyên', 'Bắc Kạn'],
    'Phú Thọ': ['Phú Thọ', 'Vĩnh Phúc', 'Hoà Bình'],
    'Bắc Ninh': ['Bắc Ninh', 'Bắc Giang'],
    'Hưng Yên': ['Hưng Yên', 'Thái Bình'],
    'Hải Phòng': ['Hải Phòng', 'Hải Dương'],
    'Ninh Bình': ['Ninh Bình', 'Hà Nam', 'Nam Định'],
    'Quảng Trị': ['Quảng Trị', 'Quảng Bình'],
    'Đà Nẵng': ['Đà Nẵng', 'Quảng Nam'],
    'Quảng Ngãi': ['Quảng Ngãi', 'Kon Tum'],
    'Gia Lai': ['Gia Lai', 'Bình Định'],
    'Đắk Lắk': ['Đắk Lắk', 'Phú Yên'],
    'Khánh Hoà': ['Khánh Hoà', 'Ninh Thuận'],
    'Lâm Đồng': ['Lâm Đồng', 'Đắk Nông', 'Bình Thuận'],
    'TP. Hồ Chí Minh': ['TP.HCM', 'Bình Dương', 'Bà Rịa - Vũng Tàu'],
    'Đồng Nai': ['Đồng Nai', 'Bình Phước'],
    'Tây Ninh': ['Tây Ninh', 'Long An'],
    'Đồng Tháp': ['Đồng Tháp', 'Tiền Giang'],
    'Vĩnh Long': ['Vĩnh Long', 'Bến Tre', 'Trà Vinh'],
    'Cần Thơ': ['Cần Thơ', 'Hậu Giang', 'Sóc Trăng'],
    'An Giang': ['An Giang', 'Kiên Giang'],
    'Cà Mau': ['Cà Mau', 'Bạc Liêu'],
  };

  /// Ghi chú ngắn gọn các tỉnh hợp nhất để người dùng dễ nhận biết.
  static String? mergedSubtitle(String province) {
    final parts = mergedComponents[province];
    if (parts == null || parts.length < 2) return null;
    return 'Hợp nhất: ${parts.join(', ')}';
  }

  /// Kiểm tra tỉnh có khớp từ khoá tìm kiếm (hỗ trợ cả tên mới, không dấu và tên tỉnh cũ trước sáp nhập).
  static bool matchesSearch(String province, String rawQuery) {
    final q = _stripAccents(rawQuery.trim().toLowerCase());
    if (q.isEmpty) return true;
    if (_stripAccents(province.toLowerCase()).contains(q)) return true;

    final parts = mergedComponents[province];
    if (parts != null) {
      for (final part in parts) {
        if (_stripAccents(part.toLowerCase()).contains(q)) return true;
      }
    }
    if (province == 'TP. Huế' && 'thua thien hue'.contains(q)) return true;
    if (province == 'TP. Hồ Chí Minh' && ('sai gon'.contains(q) || 'vung tau'.contains(q))) {
      return true;
    }
    return false;
  }

  /// Chuẩn hoá tên tỉnh bất kỳ (kể cả tên cũ trước 07/2025) về đúng tên chuẩn trong 34 tỉnh/thành.
  static String normalizeProvinceName(String name) {
    final trimmed = name.trim();
    return formerToMergedProvince[trimmed] ?? trimmed;
  }

  /// Offline reference points (thành phố, thị xã, huyện lỵ) phủ kín toàn bộ 63 vùng địa lý,
  /// tự động ánh xạ về 34 tỉnh/thành phố mới thông qua [formerToMergedProvince].
  /// Flat list format: [lat1, lng1, lat2, lng2, ...].
  static const Map<String, List<double>> _seeds = {
    'TP. Hồ Chí Minh': [
      10.776, 106.700, 10.850, 106.770, 10.973, 106.493, 10.886, 106.592,
      10.688, 106.594, 10.695, 106.740, 10.411, 106.954, 10.660, 106.790,
      10.867, 106.654, 10.790, 106.630, 10.800, 106.860, 10.870, 106.800,
      10.740, 106.660, 10.830, 106.680, 11.030, 106.450, 10.580, 106.880,
    ],
    'Bình Dương': [
      10.980, 106.652, 10.925, 106.713, 10.906, 106.769, 11.060, 106.790,
      11.150, 106.590, 11.260, 106.620, 11.280, 106.360, 11.290, 106.800,
      11.130, 106.850, 11.050, 106.600, 11.200, 106.480,
    ],
    'Đồng Nai': [
      10.957, 106.843, 10.950, 107.005, 10.785, 106.951, 10.700, 106.890,
      10.935, 107.240, 10.920, 107.400, 10.940, 107.140, 11.190, 107.340,
      11.270, 107.430, 11.080, 107.030, 10.800, 107.250, 11.330, 107.470,
      11.050, 107.200, 10.870, 107.080, 11.000, 106.920, 10.750, 107.420,
    ],
    'Lâm Đồng': [
      11.940, 108.458, 11.548, 107.807, 11.578, 108.072, 11.735, 108.370,
      11.820, 108.200, 11.430, 107.620, 11.500, 107.500, 11.580, 107.360,
      12.000, 108.420, 11.750, 108.550, 11.680, 107.730, 12.050, 108.170,
      11.450, 107.720, 11.620, 107.950, 11.380, 107.580,
    ],
    'Bình Phước': [
      11.535, 106.883, 11.650, 106.600, 11.830, 106.990, 11.840, 106.590,
      11.770, 107.250, 11.430, 106.660, 11.980, 106.820, 11.480, 106.950,
      11.600, 107.100, 11.400, 107.000,
    ],
    'Tây Ninh': [
      11.310, 106.100, 11.030, 106.360, 11.080, 106.260, 11.280, 106.130,
      11.550, 106.000, 11.570, 106.170, 11.370, 106.230, 11.130, 106.150,
      11.300, 105.970, 11.700, 106.100, 11.200, 106.300,
    ],
    'Long An': [
      10.535, 106.413, 10.640, 106.490, 10.880, 106.390, 10.610, 106.670,
      10.510, 106.600, 10.860, 106.270, 10.660, 106.170, 10.600, 105.950,
      10.770, 105.930, 10.880, 105.790, 10.830, 105.660, 10.600, 106.400,
      10.460, 106.500, 10.520, 106.500, 10.750, 106.500, 10.730, 106.300,
    ],
    'Tiền Giang': [
      10.360, 106.360, 10.360, 106.670, 10.410, 106.110, 10.340, 106.030,
      10.500, 106.210, 10.350, 106.460, 10.290, 106.720, 10.430, 106.300,
    ],
    'Bến Tre': [
      10.240, 106.375, 10.040, 106.590, 10.120, 106.330, 9.950, 106.530,
      10.180, 106.700, 10.260, 106.130, 10.100, 106.450,
    ],
    'Vĩnh Long': [
      10.253, 105.972, 9.970, 105.920, 10.070, 105.830, 10.050, 106.000,
      10.090, 106.180, 10.200, 106.010,
    ],
    'Trà Vinh': [
      9.935, 106.345, 9.800, 106.450, 9.630, 106.490, 9.810, 106.190,
      9.990, 106.210, 9.870, 106.060, 9.700, 106.270,
    ],
    'Đồng Tháp': [
      10.460, 105.630, 10.290, 105.760, 10.810, 105.340, 10.550, 105.820,
      10.730, 105.520, 10.290, 105.660, 10.250, 105.870, 10.870, 105.470,
      10.360, 105.520, 10.620, 105.680,
    ],
    'An Giang': [
      10.386, 105.435, 10.700, 105.120, 10.800, 105.240, 10.420, 104.990,
      10.600, 104.950, 10.550, 105.400, 10.300, 105.260, 10.660, 105.270,
      10.570, 105.180,
    ],
    'Kiên Giang': [
      10.012, 105.081, 10.380, 104.490, 10.220, 103.960, 10.250, 104.620,
      10.180, 104.930, 10.110, 105.280, 9.910, 105.310, 9.810, 105.060,
      9.510, 105.260, 9.600, 105.100, 9.730, 105.270, 10.400, 103.950,
    ],
    'Cần Thơ': [
      10.030, 105.770, 10.110, 105.620, 10.270, 105.530, 10.000, 105.780,
      9.990, 105.670, 10.200, 105.400, 10.100, 105.430,
    ],
    'Hậu Giang': [
      9.780, 105.470, 9.820, 105.820, 9.680, 105.570, 9.930, 105.650,
      9.800, 105.720,
    ],
    'Sóc Trăng': [
      9.600, 105.970, 9.330, 105.980, 9.560, 105.600, 9.770, 105.980,
      9.610, 106.120, 9.640, 105.820, 9.510, 106.200,
    ],
    'Bạc Liêu': [
      9.285, 105.720, 9.240, 105.460, 9.560, 105.420, 9.430, 105.460,
      9.120, 105.420, 9.350, 105.660,
    ],
    'Cà Mau': [
      9.177, 105.150, 8.760, 104.990, 8.990, 105.200, 9.350, 105.100,
      9.400, 104.970, 9.080, 104.970, 8.940, 105.010, 8.650, 104.970,
    ],
    'Bà Rịa - Vũng Tàu': [
      10.346, 107.084, 10.500, 107.170, 10.580, 107.050, 10.650, 107.250,
      10.560, 107.400, 10.400, 107.230, 8.680, 106.610, 10.560, 107.550,
    ],
    'Bình Thuận': [
      10.928, 108.100, 10.930, 108.280, 10.660, 107.770, 10.750, 107.620,
      11.100, 107.690, 11.170, 107.530, 11.220, 108.500, 11.220, 108.730,
      11.080, 108.130, 10.870, 107.920, 10.520, 108.930, 11.000, 107.850,
    ],
    'Ninh Thuận': [
      11.565, 108.990, 11.650, 109.050, 11.750, 108.800, 11.480, 108.930,
      11.380, 108.870, 11.870, 108.850, 11.730, 109.080,
    ],
    'Khánh Hoà': [
      12.240, 109.200, 11.920, 109.160, 12.490, 109.130, 12.700, 109.230,
      12.260, 109.100, 12.280, 108.890, 12.020, 108.900, 12.050, 109.130,
    ],
    'Đắk Nông': [
      12.000, 107.690, 12.450, 107.620, 12.250, 107.600, 12.380, 107.880,
      12.660, 107.880, 12.200, 107.400, 11.980, 107.500, 12.050, 107.900,
    ],
    'Đắk Lắk': [
      12.667, 108.040, 12.860, 108.270, 12.810, 108.450, 12.700, 108.760,
      12.500, 108.450, 12.400, 108.180, 13.100, 107.890, 12.710, 108.300,
      13.230, 108.200, 12.850, 107.800, 12.970, 108.370,
    ],
    'Gia Lai': [
      13.980, 108.000, 13.950, 108.660, 13.390, 108.440, 13.700, 108.080,
      13.800, 107.670, 13.750, 107.880, 14.130, 108.530, 13.210, 108.660,
      13.990, 108.260, 13.990, 107.860, 14.080, 107.990, 14.030, 108.120,
      13.530, 108.300, 13.760, 108.530,
    ],
    'Kon Tum': [
      14.350, 108.000, 14.530, 107.930, 14.700, 107.830, 14.720, 107.690,
      15.080, 107.730, 14.650, 108.300, 14.420, 107.780, 14.550, 108.210,
      14.150, 107.500,
    ],
    'Phú Yên': [
      13.090, 109.300, 13.450, 109.220, 13.370, 109.110, 13.050, 108.980,
      12.920, 108.930, 12.930, 109.370, 12.980, 109.200, 13.250, 109.210,
    ],
    'Bình Định': [
      13.780, 109.220, 13.890, 109.110, 14.430, 109.020, 14.000, 109.050,
      13.950, 108.900, 14.220, 108.780, 14.550, 108.880, 14.180, 109.050,
      13.620, 108.990,
    ],
    'Quảng Ngãi': [
      15.120, 108.800, 14.810, 108.960, 15.300, 108.770, 15.040, 108.470,
      14.770, 108.730, 14.950, 108.880, 15.380, 109.120, 15.250, 108.520,
      14.950, 108.670,
    ],
    'Quảng Nam': [
      15.570, 108.470, 15.880, 108.330, 15.890, 108.250, 15.430, 108.660,
      15.730, 108.370, 15.830, 108.260, 15.840, 108.070, 15.680, 108.200,
      15.490, 108.310, 15.570, 108.100, 15.340, 108.230, 15.060, 108.100,
      15.750, 107.830, 15.920, 107.630, 15.860, 107.450, 15.390, 107.860,
    ],
    'Đà Nẵng': [
      16.060, 108.220, 16.070, 108.150, 16.100, 108.250, 16.000, 108.100,
      16.000, 108.260, 15.990, 107.990, 16.120, 108.130,
    ],
    'TP. Huế': [
      16.460, 107.590, 16.280, 107.870, 16.240, 108.060, 16.270, 107.230,
      16.400, 107.680, 16.570, 107.360, 16.480, 107.710, 16.160, 107.700,
      16.580, 107.500,
    ],
    'Quảng Trị': [
      16.820, 107.100, 16.750, 107.190, 17.020, 107.030, 16.620, 106.730,
      16.680, 107.250, 16.790, 106.990, 16.920, 107.060, 16.600, 106.950,
      16.620, 106.600,
    ],
    'Quảng Bình': [
      17.470, 106.620, 17.750, 106.420, 17.210, 106.790, 17.590, 106.280,
      17.880, 106.020, 17.800, 105.950, 17.860, 106.360, 17.330, 106.670,
      17.550, 106.500,
    ],
    'Hà Tĩnh': [
      18.340, 105.900, 18.530, 105.710, 18.070, 106.290, 18.180, 105.700,
      18.520, 105.430, 18.250, 106.000, 18.660, 105.770, 18.380, 105.480,
      18.450, 105.770, 18.000, 106.100,
    ],
    'Nghệ An': [
      18.680, 105.680, 18.820, 105.720, 18.980, 105.590, 19.150, 105.650,
      19.250, 105.720, 19.320, 105.430, 19.050, 104.880, 19.280, 104.450,
      19.400, 104.130, 18.900, 105.310, 18.790, 105.320, 19.320, 105.170,
      19.630, 104.930, 18.930, 105.080, 18.700, 105.500, 19.550, 105.100,
      19.000, 105.470,
    ],
    'Thanh Hoá': [
      19.800, 105.780, 19.740, 105.900, 20.080, 105.860, 19.420, 105.750,
      19.930, 105.500, 20.080, 105.370, 20.210, 105.470, 20.380, 105.250,
      20.380, 104.950, 20.530, 104.600, 20.150, 105.240, 19.900, 105.340,
      19.580, 105.570, 19.630, 105.380, 19.620, 105.680, 19.930, 105.890,
      20.000, 105.830, 20.130, 105.600, 20.040, 105.650, 20.250, 104.820,
      19.830, 105.600,
    ],
    'Ninh Bình': [
      20.250, 105.970, 20.160, 105.920, 20.320, 105.750, 20.050, 106.100,
      20.330, 105.870, 20.190, 106.080, 20.290, 105.920,
    ],
    'Nam Định': [
      20.430, 106.170, 20.250, 106.450, 20.150, 106.300, 20.100, 106.180,
      20.320, 106.020, 20.380, 106.100, 20.300, 106.350, 20.250, 106.220,
      20.460, 106.120,
    ],
    'Thái Bình': [
      20.450, 106.340, 20.590, 106.220, 20.650, 106.350, 20.540, 106.520,
      20.400, 106.500, 20.400, 106.420, 20.430, 106.280, 20.550, 106.350,
    ],
    'Hà Nam': [
      20.540, 105.910, 20.630, 105.970, 20.570, 105.850, 20.450, 105.930,
      20.550, 106.080, 20.500, 106.020,
    ],
    'Hưng Yên': [
      20.650, 106.050, 20.970, 106.030, 20.930, 106.080, 20.930, 105.930,
      20.830, 105.980, 20.820, 106.100, 20.730, 106.030, 20.710, 106.200,
      20.880, 106.030,
    ],
    'Hải Dương': [
      20.940, 106.330, 21.130, 106.400, 21.000, 106.500, 20.970, 106.170,
      20.860, 106.290, 20.730, 106.400, 20.780, 106.220, 20.820, 106.400,
      20.930, 106.500, 21.000, 106.330, 20.880, 106.180,
    ],
    'Hải Phòng': [
      20.860, 106.680, 20.810, 106.630, 20.930, 106.670, 20.820, 106.560,
      20.720, 106.550, 20.690, 106.470, 20.720, 106.780, 20.730, 107.050,
      20.880, 106.600, 20.750, 106.670,
    ],
    'Quảng Ninh': [
      20.950, 107.080, 21.020, 107.300, 21.030, 106.770, 21.080, 106.520,
      20.930, 106.800, 21.520, 107.970, 21.330, 107.400, 21.070, 107.420,
      21.050, 107.050, 21.530, 107.400, 21.450, 107.750, 21.270, 107.280,
      20.980, 107.770,
    ],
    'Hà Nội': [
      21.030, 105.850, 21.140, 105.850, 21.260, 105.850, 21.020, 105.940,
      20.940, 105.840, 20.970, 105.780, 21.140, 105.500, 21.200, 105.420,
      21.030, 105.550, 20.990, 105.640, 20.880, 105.650, 20.680, 105.730,
      20.730, 105.770, 20.870, 105.860, 20.740, 105.900, 21.180, 105.720,
      21.100, 105.670, 21.110, 105.570, 20.860, 105.770, 21.030, 105.700,
      21.070, 105.770, 21.040, 105.890,
    ],
    'Vĩnh Phúc': [
      21.310, 105.600, 21.240, 105.700, 21.460, 105.640, 21.420, 105.460,
      21.300, 105.660, 21.220, 105.580, 21.250, 105.500, 21.370, 105.550,
      21.470, 105.370,
    ],
    'Bắc Ninh': [
      21.180, 106.070, 21.120, 105.960, 21.130, 106.030, 21.150, 106.170,
      21.050, 106.080, 21.050, 106.200, 21.020, 106.220, 21.210, 105.950,
    ],
    'Bắc Giang': [
      21.270, 106.190, 21.380, 106.620, 21.330, 106.850, 21.290, 106.400,
      21.330, 105.970, 21.270, 106.100, 21.520, 106.120, 21.370, 106.100,
      21.370, 106.250, 21.200, 106.240,
    ],
    'Lạng Sơn': [
      21.850, 106.760, 21.940, 106.700, 21.500, 106.350, 21.670, 106.620,
      21.750, 106.920, 21.540, 107.100, 21.900, 106.320, 22.070, 106.370,
      22.300, 106.500, 21.850, 106.550, 21.870, 106.850, 22.030, 106.580,
    ],
    'Cao Bằng': [
      22.670, 106.260, 22.830, 106.520, 22.900, 106.120, 22.950, 105.670,
      22.650, 105.950, 22.530, 106.450, 22.480, 106.320, 22.850, 105.480,
      22.700, 106.680,
    ],
    'Bắc Kạn': [
      22.150, 105.830, 22.400, 105.620, 21.880, 105.780, 22.430, 106.000,
      22.200, 106.100, 22.180, 105.570, 22.250, 105.850, 22.600, 105.680,
    ],
    'Thái Nguyên': [
      21.590, 105.840, 21.480, 105.840, 21.420, 105.870, 21.630, 105.630,
      21.920, 105.630, 21.770, 105.730, 21.750, 106.070, 21.650, 105.920,
      21.480, 106.000,
    ],
    'Tuyên Quang': [
      21.820, 105.210, 21.700, 105.400, 21.900, 105.250, 22.070, 105.030,
      22.150, 105.270, 22.350, 105.400, 22.450, 105.220,
    ],
    'Hà Giang': [
      22.820, 104.980, 23.280, 105.360, 23.160, 105.410, 23.120, 105.150,
      23.070, 104.980, 22.500, 104.870, 22.670, 104.980, 22.750, 104.680,
      22.650, 104.480, 22.730, 105.300, 22.400, 104.620,
    ],
    'Lào Cai': [
      22.490, 103.970, 22.340, 103.840, 22.540, 104.290, 22.370, 104.150,
      22.250, 104.450, 22.070, 104.200, 22.530, 103.880, 22.770, 104.120,
      22.700, 104.280,
    ],
    'Yên Bái': [
      21.720, 104.900, 21.600, 104.510, 21.850, 104.080, 21.880, 104.690,
      22.100, 104.750, 21.700, 104.800, 21.470, 104.380, 21.780, 105.030,
    ],
    'Phú Thọ': [
      21.320, 105.400, 21.400, 105.230, 21.200, 105.180, 21.570, 105.000,
      21.620, 105.180, 21.100, 104.980, 21.400, 105.100, 21.150, 105.300,
      21.370, 105.030, 21.320, 105.300, 21.480, 105.150,
    ],
    'Hoà Bình': [
      20.810, 105.340, 20.660, 105.080, 20.880, 105.530, 20.670, 105.530,
      20.480, 105.450, 20.620, 105.250, 20.710, 105.320, 20.880, 105.250,
      20.400, 105.630, 20.470, 105.750,
    ],
    'Sơn La': [
      21.330, 103.910, 20.850, 104.630, 21.170, 104.030, 21.050, 104.300,
      21.430, 103.680, 21.850, 103.580, 21.250, 104.420, 21.250, 104.650,
      21.050, 103.730, 20.880, 103.530, 20.780, 104.750, 21.520, 104.030,
    ],
    'Điện Biên': [
      21.390, 103.020, 22.030, 103.150, 21.580, 103.420, 22.180, 102.480,
      21.850, 103.350, 21.800, 103.070, 21.250, 103.250, 21.520, 103.220,
      21.950, 102.880,
    ],
    'Lai Châu': [
      22.400, 103.460, 22.350, 103.600, 22.530, 103.350, 22.360, 103.250,
      22.380, 102.820, 21.950, 103.880, 22.150, 103.750, 22.200, 103.000,
    ],
  };

  static List<_ProvinceSeed>? _seedCache;
  static final Map<int, String> _cellCache = {};

  static List<_ProvinceSeed> get _allSeeds {
    final cached = _seedCache;
    if (cached != null) return cached;
    final list = <_ProvinceSeed>[];
    _seeds.forEach((name, flat) {
      final canonical = normalizeProvinceName(name);
      for (int i = 0; i + 1 < flat.length; i += 2) {
        list.add(_ProvinceSeed(canonical, flat[i], flat[i + 1]));
      }
    });
    _seedCache = list;
    return list;
  }

  /// Whether coordinates fall inside the approximate Vietnam bounding box
  /// (including offshore islands such as Côn Đảo & Phú Quốc).
  static bool isInsideVietnam(double lat, double lng) {
    return lat >= 8.0 && lat <= 23.6 && lng >= 102.0 && lng <= 110.0;
  }

  /// Resolves a coordinate to one of the 34 provinces/cities fully offline using
  /// the nearest administrative reference point. Results are cached per ~1km cell.
  static String provinceForCoordinate(double lat, double lng) {
    final cellLat = (lat * 100).floor();
    final cellLng = (lng * 100).floor();
    final key = (cellLat + 100000) * 1000000 + (cellLng + 100000);
    final hit = _cellCache[key];
    if (hit != null) return hit;

    // Evaluate at the cell centre so the cache is deterministic.
    final cLat = (cellLat + 0.5) / 100.0;
    final cLng = (cellLng + 0.5) / 100.0;
    final cosLat = _cosDeg(cLat);

    String best = 'TP. Hồ Chí Minh';
    double bestDist = double.infinity;
    for (final seed in _allSeeds) {
      final dLat = seed.lat - cLat;
      final dLng = (seed.lng - cLng) * cosLat;
      final d = dLat * dLat + dLng * dLng;
      if (d < bestDist) {
        bestDist = d;
        best = seed.province;
      }
    }

    if (_cellCache.length > 200000) _cellCache.clear();
    _cellCache[key] = best;
    return best;
  }

  static double _cosDeg(double deg) {
    final rad = deg * 3.141592653589793 / 180.0;
    final x2 = rad * rad;
    return 1 - x2 / 2 + x2 * x2 / 24 - x2 * x2 * x2 / 720;
  }

  /// Text-based fallback: returns the province mentioned LAST in the address
  /// (supporting both the 34 current names and all former province/city aliases).
  static String? matchProvinceFromText(String? address) {
    if (address == null || address.trim().isEmpty) return null;
    final text = _stripAccents(address.toLowerCase());

    String? best;
    int bestPos = -1;
    int bestLen = 0;

    void consider(String keyword, String province) {
      final pos = text.lastIndexOf(keyword);
      if (pos < 0) return;
      if (pos > bestPos || (pos == bestPos && keyword.length > bestLen)) {
        bestPos = pos;
        bestLen = keyword.length;
        best = province;
      }
    }

    for (final p in allProvinces) {
      consider(_stripAccents(p.toLowerCase()), p);
    }
    formerToMergedProvince.forEach((former, merged) {
      consider(_stripAccents(former.toLowerCase()), merged);
    });
    consider('ho chi minh', 'TP. Hồ Chí Minh');
    consider('sai gon', 'TP. Hồ Chí Minh');
    consider('tphcm', 'TP. Hồ Chí Minh');
    consider('vung tau', 'TP. Hồ Chí Minh');
    consider('thu dau mot', 'TP. Hồ Chí Minh');
    consider('ha noi', 'Hà Nội');
    consider('da nang', 'Đà Nẵng');
    consider('hoi an', 'Đà Nẵng');
    consider('thua thien hue', 'TP. Huế');
    consider('hue', 'TP. Huế');
    consider('da lat', 'Lâm Đồng');
    consider('phan thiet', 'Lâm Đồng');
    consider('nha trang', 'Khánh Hoà');
    consider('quy nhon', 'Gia Lai');
    consider('phu quoc', 'An Giang');
    consider('sa pa', 'Lào Cai');
    consider('sapa', 'Lào Cai');
    consider('ha long', 'Quảng Ninh');
    return best;
  }

  /// Matches a location to one of Vietnam's 34 provinces/cities.
  static String matchProvince(double lat, double lng, String? address) {
    if (isInsideVietnam(lat, lng)) {
      return provinceForCoordinate(lat, lng);
    }
    final fromText = matchProvinceFromText(address);
    if (fromText != null) return fromText;
    if (lat == 0.0 && lng == 0.0) return 'TP. Hồ Chí Minh';
    return provinceForCoordinate(lat, lng);
  }

  static String _stripAccents(String input) {
    const vietnamese =
        'àáạảãâầấậẩẫăằắặẳẵèéẹẻẽêềếệểễìíịỉĩòóọỏõôồốộổỗơờớợởỡùúụủũưừứựửữỳýỵỷỹđ';
    const latin =
        'aaaaaaaaaaaaaaaaaeeeeeeeeeeeiiiiiooooooooooooooooouuuuuuuuuuuyyyyyd';
    final buffer = StringBuffer();
    for (final rune in input.runes) {
      final ch = String.fromCharCode(rune);
      final idx = vietnamese.indexOf(ch);
      buffer.write(idx >= 0 ? latin[idx] : ch);
    }
    return buffer.toString();
  }
}

class _ProvinceSeed {
  final String province;
  final double lat;
  final double lng;
  const _ProvinceSeed(this.province, this.lat, this.lng);
}
