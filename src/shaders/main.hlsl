cbuffer Frame : register(b0, space1) {
    float4 pixel_to_clip;
};

struct Vertex {
    float2 position : TEXCOORD0;
    float4 color    : TEXCOORD1;
    float2 local    : TEXCOORD2;
    float4 params   : TEXCOORD3;
};

struct Pixel {
    float4 position : SV_Position;
    float4 color    : TEXCOORD0;
    float2 local    : TEXCOORD1;
    nointerpolation float4 params : TEXCOORD2;
};

Pixel vs_main(Vertex v) {
    Pixel p;
    p.position = float4(v.position * pixel_to_clip.xy + float2(-1, 1), 0, 1);
    p.color    = v.color;
    p.local    = v.local;
    p.params   = v.params;
    return p;
}

float4 ps_solid(Pixel p) : SV_Target0 {
    return p.color;
}

#ifdef FOCUS_SPIRV
[[vk::combinedImageSampler]][[vk::binding(0, 2)]]
#endif
Texture2D<float> text_atlas : register(t0, space2);

#ifdef FOCUS_SPIRV
[[vk::combinedImageSampler]][[vk::binding(0, 2)]]
#endif
SamplerState text_sampler : register(s0, space2);

float4 ps_text(Pixel p) : SV_Target0 {
    float coverage = text_atlas.Sample(text_sampler, p.local);
    return float4(p.color.rgb, p.color.a * coverage);
}

float4 ps_text_lcd_r(Pixel p) : SV_Target0 {
    float coverage = text_atlas.Sample(text_sampler, p.local, int2(-1, 0));
    return float4(p.color.rgb, p.color.a * coverage);
}

float4 ps_text_lcd_b(Pixel p) : SV_Target0 {
    float coverage = text_atlas.Sample(text_sampler, p.local, int2(1, 0));
    return float4(p.color.rgb, p.color.a * coverage);
}

float4 ps_rounded(Pixel p) : SV_Target0 {
    float2 half_size = p.params.xy;
    float radius   = p.params.z;
    float softness = p.params.w;
    float distance = length(max(abs(p.local) - half_size + radius, 0.0)) - radius;

    float coverage;
    if (softness > 0.0) {
        coverage = 1.0 - smoothstep(0.0, softness, distance);
    } else if (softness < 0.0) {
        coverage = 1.0 - smoothstep(0.0, -softness, -distance);
    } else {
        coverage = distance <= 0.0 ? 1.0 : 0.0;
    }

    return float4(p.color.rgb, p.color.a * coverage);
}

float3 hsl_to_rgb(float h, float s, float l) {
    float3 rgb = saturate(abs(frac(h + float3(0, 2.0 / 3.0, 1.0 / 3.0)) * 6.0 - 3.0) - 1.0);
    return l + (rgb - 0.5) * s * (1.0 - abs(2.0 * l - 1.0));
}

float4 ps_gradient(Pixel p) : SV_Target0
{
    float2 uv = float2(p.local.x, 1.0 - p.local.y);
    float x = uv.x;
    float y = uv.y;
    float v = p.params.y;
    float3 rgb = 0.0;

    switch ((uint)p.params.x)
    {
        case 0x00: rgb = float3(v, x, y); break;
        case 0x01: rgb = float3(x, v, y); break;
        case 0x02: rgb = float3(x, y, v); break;
        case 0x03: rgb = hsl_to_rgb(v, x, y); break;
        case 0x04: rgb = hsl_to_rgb(x, v, y); break;
        case 0x05: rgb = hsl_to_rgb(x, y, v); break;

        case 0x10: rgb = float3(y, 0, 0); break;
        case 0x11: rgb = float3(0, y, 0); break;
        case 0x12: rgb = float3(0, 0, y); break;
        case 0x13: rgb = hsl_to_rgb(y, 1, 0.5); break;
        case 0x14: rgb = hsl_to_rgb(v, y, 0.5); break;
        case 0x15: rgb = hsl_to_rgb(v, 1, y); break;
        case 0x16: rgb = y; break;

        case 0x20: rgb = float3(x, 0, 0); break;
        case 0x21: rgb = float3(0, x, 0); break;
        case 0x22: rgb = float3(0, 0, x); break;
        case 0x23: rgb = hsl_to_rgb(x, 1, 0.5); break;
        case 0x24: rgb = hsl_to_rgb(v, x, 0.5); break;
        case 0x25: rgb = hsl_to_rgb(v, 1, x); break;
        case 0x26: rgb = x; break;
    }

    float2 k = float2(12.9898, 78.233);
    float3 noise = frac(sin(float3(
        dot(uv, k),
        dot(uv * float2(2, 1), k),
        dot(uv * 2, k))) * 43758.5453);
    float3 scaled = saturate(rgb) * 255.0;
    rgb = (floor(scaled) + 1.0 - step(frac(scaled), noise)) / 255.0;
    return float4(rgb, p.color.a);
}
