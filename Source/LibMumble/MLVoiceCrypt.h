#pragma once
#import <Foundation/Foundation.h>
#include <mumble/CryptOCB2.hpp>
#include <algorithm>
#include <array>
#include <cstdint>
class MLVoiceCrypt {
public:
    bool setup(mumble::BufViewConst key, mumble::BufViewConst outbound, mumble::BufViewConst inbound) {
        if (key.size() != 16 || outbound.size() != 16 || inbound.size() != 16) return false;
        valid = encryptor.setKey(key) && decryptor.setKey(key);
        std::copy(outbound.begin(), outbound.end(), sendNonce.begin()); return resync(inbound) && valid;
    }
    bool resync(mumble::BufViewConst nonce) {
        if (nonce.size() != 16) return false;
        std::copy(nonce.begin(), nonce.end(), receiveNonce.begin()); seen.fill(false); return true;
    }
    size_t encryptInto(mumble::BufView out, mumble::BufViewConst data) {
        if (!valid || data.empty() || out.size() < data.size() + 4) return 0;
        step(sendNonce, 0, 1); encryptor.setNonce(sendNonce); std::array<std::byte, 16> tag;
        if (encryptor.encrypt(out.subspan(4, data.size()), data, tag) != data.size()) return 0;
        out[0] = sendNonce[0]; std::copy_n(tag.begin(), 3, out.begin() + 1); return data.size() + 4;
    }
    mumble::Buf encrypt(mumble::BufViewConst data) {
        if (!valid || data.empty()) return {}; mumble::Buf pkt(data.size() + 4); return encryptInto(pkt, data) ? pkt : mumble::Buf{};
    }
    size_t decryptInto(mumble::BufView out, mumble::BufViewConst pkt) {
        if (!valid || pkt.size() <= 4 || out.size() < pkt.size() - 4) return 0;
        auto cand = receiveNonce; int low = std::to_integer<uint8_t>(pkt[0]), cur = std::to_integer<uint8_t>(cand[0]), diff = ((low - cur + 128) & 255) - 128;
        if (!diff || diff < -30) return 0;
        bool late = diff < 0; if (late && low > cur) step(cand, 1, -1); else if (!late && low < cur) step(cand, 1, 1);
        cand[0] = pkt[0]; if (seen[low] && history[low] == cand) return 0;
        decryptor.setNonce(cand); size_t len = pkt.size() - 4;
        if (decryptor.decrypt(out.first(len), pkt.subspan(4), pkt.subspan(1, 3)) != len) return 0;
        history[low] = cand; seen[low] = true; if (!late) receiveNonce = cand;
        ++good; if (late) { ++latePackets; if (lost) --lost; } else lost += static_cast<uint32_t>(diff - 1);
        return len;
    }
    mumble::Buf decrypt(mumble::BufViewConst pkt) {
        if (!valid || pkt.size() <= 4) return {}; mumble::Buf plain(pkt.size() - 4); return decryptInto(plain, pkt) ? plain : mumble::Buf{};
    }
    bool valid = false; uint32_t good = 0, latePackets = 0, lost = 0; std::array<std::byte, 16> sendNonce{}, receiveNonce{};
private:
    static void step(std::array<std::byte, 16> &n, size_t i, int d) {
        for (; i < n.size(); ++i) { uint8_t v = static_cast<uint8_t>(std::to_integer<uint8_t>(n[i]) + d); n[i] = std::byte(v); if (v != (d > 0 ? 0 : 255)) break; }
    }
    mumble::CryptOCB2 encryptor, decryptor; std::array<std::array<std::byte, 16>, 256> history{}; std::array<bool, 256> seen{};
};
