// Offline Core Image kernel for the macOS extended-range display layer.
// The gain and color operations match VNCBrightnessPresenter's SDR source.
#include <metal_stdlib>
#include <CoreImage/CoreImage.h>

using namespace metal;

extern "C" {
    namespace coreimage {
        float4 vncBrightness(sample_t color, float gain) {
            if (gain <= 1.0f) {
                return color;
            }

            float alpha = color.a;
            float3 base = color.rgb / max(alpha, 0.0001f);
            float brightness = max(base.r, max(base.g, base.b));
            float highlightWeight = smoothstep(0.18f, 0.82f, brightness);
            float appliedGain = mix(1.0f, gain, highlightWeight);
            float3 boosted = color.rgb * appliedGain;

            float amount = 1.0f + (appliedGain - 1.0f) * 0.5f;
            float outputLuma = dot(boosted, float3(0.2126f, 0.7152f, 0.0722f));
            boosted = max(mix(float3(outputLuma), boosted, amount), float3(0.0f));
            return float4(boosted, alpha);
        }
    }
}
