// Stand-in for the protoc-generated cardboard_device.pb.h, so the Cardboard SDK builds without
// Protobuf-C++. The SDK only ever parses DeviceParams (viewer parameters from a QR code or the
// built-in Cardboard v1 defaults) and reads a few fields, so a small proto2 wire-format decoder
// for that one message is enough. Field numbers follow proto/cardboard_device.proto in the SDK.

#ifndef MACLAND_CARDBOARD_DEVICE_PB_H_
#define MACLAND_CARDBOARD_DEVICE_PB_H_

#include <cstdint>
#include <cstring>
#include <string>
#include <vector>

namespace cardboard {

class DeviceParams {
 public:
  enum VerticalAlignmentType { BOTTOM = 0, CENTER = 1, TOP = 2 };
  enum ButtonType { NONE = 0, MAGNET = 1, TOUCH = 2, INDIRECT_TOUCH = 3 };

  const std::string& vendor() const { return vendor_; }
  const std::string& model() const { return model_; }
  float screen_to_lens_distance() const { return screen_to_lens_distance_; }
  float inter_lens_distance() const { return inter_lens_distance_; }
  int left_eye_field_of_view_angles_size() const { return static_cast<int>(fov_.size()); }
  float left_eye_field_of_view_angles(int i) const { return fov_.at(i); }
  VerticalAlignmentType vertical_alignment() const { return vertical_alignment_; }
  float tray_to_lens_distance() const { return tray_to_lens_distance_; }
  int distortion_coefficients_size() const { return static_cast<int>(distortion_.size()); }
  float distortion_coefficients(int i) const { return distortion_.at(i); }
  ButtonType primary_button() const { return primary_button_; }

  /// Decodes a serialized DeviceParams. Unknown fields are skipped. Returns false on malformed input.
  bool ParseFromArray(const void* data, int size) {
    *this = DeviceParams();
    if (data == nullptr || size < 0) return false;
    const uint8_t* p = static_cast<const uint8_t*>(data);
    const uint8_t* end = p + size;
    while (p < end) {
      uint64_t key;
      if (!Varint(&p, end, &key)) return false;
      const uint32_t field = static_cast<uint32_t>(key >> 3);
      const uint32_t wire = static_cast<uint32_t>(key & 7);
      switch (wire) {
        case 0: {  // varint
          uint64_t v;
          if (!Varint(&p, end, &v)) return false;
          if (field == 11) vertical_alignment_ = static_cast<VerticalAlignmentType>(v);
          if (field == 12) primary_button_ = static_cast<ButtonType>(v);
          break;
        }
        case 5: {  // 32-bit
          float f;
          if (!Fixed32(&p, end, &f)) return false;
          if (field == 3) screen_to_lens_distance_ = f;
          if (field == 4) inter_lens_distance_ = f;
          if (field == 6) tray_to_lens_distance_ = f;
          if (field == 5) fov_.push_back(f);          // unpacked encoding of a repeated float
          if (field == 7) distortion_.push_back(f);
          break;
        }
        case 2: {  // length-delimited
          uint64_t len;
          if (!Varint(&p, end, &len) || len > static_cast<uint64_t>(end - p)) return false;
          const uint8_t* chunk_end = p + len;
          if (field == 1) vendor_.assign(reinterpret_cast<const char*>(p), len);
          if (field == 2) model_.assign(reinterpret_cast<const char*>(p), len);
          if (field == 5 || field == 7) {  // packed repeated float
            std::vector<float>& out = field == 5 ? fov_ : distortion_;
            const uint8_t* q = p;
            while (q < chunk_end) {
              float f;
              if (!Fixed32(&q, chunk_end, &f)) return false;
              out.push_back(f);
            }
          }
          p = chunk_end;
          break;
        }
        case 1:  // 64-bit
          if (end - p < 8) return false;
          p += 8;
          break;
        default:
          return false;
      }
    }
    return true;
  }

 private:
  static bool Varint(const uint8_t** p, const uint8_t* end, uint64_t* out) {
    uint64_t v = 0;
    for (int shift = 0; shift < 64 && *p < end; shift += 7) {
      const uint8_t b = *(*p)++;
      v |= static_cast<uint64_t>(b & 0x7f) << shift;
      if ((b & 0x80) == 0) {
        *out = v;
        return true;
      }
    }
    return false;
  }

  static bool Fixed32(const uint8_t** p, const uint8_t* end, float* out) {
    if (end - *p < 4) return false;
    uint32_t bits = static_cast<uint32_t>((*p)[0]) | static_cast<uint32_t>((*p)[1]) << 8 |
                    static_cast<uint32_t>((*p)[2]) << 16 | static_cast<uint32_t>((*p)[3]) << 24;
    std::memcpy(out, &bits, sizeof(bits));
    *p += 4;
    return true;
  }

  std::string vendor_;
  std::string model_;
  float screen_to_lens_distance_ = 0;
  float inter_lens_distance_ = 0;
  std::vector<float> fov_;
  VerticalAlignmentType vertical_alignment_ = BOTTOM;
  float tray_to_lens_distance_ = 0;
  std::vector<float> distortion_;
  ButtonType primary_button_ = MAGNET;
};

}  // namespace cardboard

#endif  // MACLAND_CARDBOARD_DEVICE_PB_H_
