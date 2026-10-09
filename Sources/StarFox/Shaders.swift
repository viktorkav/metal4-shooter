let shaderSource = #"""
#include <metal_stdlib>
using namespace metal;

// Layout espelha MeshVertex em Swift (64 bytes).
struct Vertex {
    float4 p;
    float4 n;
    float4 c;
    float4 uv;
};

struct FrameUniforms {
    float4x4 viewProj;
    float4x4 invViewProj;
    float4x4 lightViewProj;
    float4 cameraPos_time;     // xyz = posição da câmera, w = tempo (s)
    float4 lightDir_resX;      // xyz = dir da luz (normalizada), w = largura do framebuffer
    float4 fogColor_density;   // rgb = cor da névoa, w = densidade
    float4 misc;               // x = altura do framebuffer
};

struct DrawUniforms {
    float4x4 model;
    float4 baseColor;
    float4 params;             // x = emissive, y = flash (branco), z = sem fog (0/1), w = alpha mult
    float4 params2;            // x = detalhe procedural, y = especular, z = pot. especular, w = rim
};


static float hash13(float3 p) {
    p = fract(p * 0.1031);
    p += dot(p, p.zyx + 31.32);
    return fract((p.x + p.y) * p.z);
}

static float vnoise(float3 p) {
    float3 i = floor(p);
    float3 fr = fract(p);
    float3 u = fr * fr * (3.0 - 2.0 * fr);
    float a = hash13(i);
    float b = hash13(i + float3(1, 0, 0));
    float c = hash13(i + float3(0, 1, 0));
    float d = hash13(i + float3(1, 1, 0));
    float e = hash13(i + float3(0, 0, 1));
    float f1 = hash13(i + float3(1, 0, 1));
    float g = hash13(i + float3(0, 1, 1));
    float h = hash13(i + float3(1, 1, 1));
    return mix(mix(mix(a, b, u.x), mix(c, d, u.x), u.y),
               mix(mix(e, f1, u.x), mix(g, h, u.x), u.y), u.z);
}

struct VOut {
    float4 pos [[position]];
    float3 worldPos;
    float3 normal;
    float4 vColor;
    float viewDist;
    float2 uv;
};

vertex VOut vs_scene(uint vid [[vertex_id]],
                     device const Vertex* vertices [[buffer(0)]],
                     constant FrameUniforms& f [[buffer(1)]],
                     constant DrawUniforms& d [[buffer(2)]],
                     device const uint* indices [[buffer(3)]]) {
    Vertex v = vertices[indices[vid]];
    float4 w = d.model * float4(v.p.xyz, 1.0);
    VOut o;
    o.pos = f.viewProj * w;
    o.worldPos = w.xyz;
    o.normal = (d.model * float4(v.n.xyz, 0.0)).xyz;
    o.vColor = v.c;
    o.viewDist = length(w.xyz - f.cameraPos_time.xyz);
    o.uv = v.uv.xy;
    return o;
}

fragment float4 fs_scene(VOut in [[stage_in]],
                         constant FrameUniforms& f [[buffer(1)]],
                         constant DrawUniforms& d [[buffer(2)]],
                         texture2d<float> shadowTex [[texture(1)]],
                         texture2d<float> baseColorTex [[texture(2)]],
                         sampler smp [[sampler(0)]],
                         sampler materialSampler [[sampler(1)]]) {
    float3 N = in.normal / max(length(in.normal), 1e-4);
    float3 L = normalize(-f.lightDir_resX.xyz);
    float3 Vv = f.cameraPos_time.xyz - in.worldPos;
    float3 V = Vv / max(length(Vv), 1e-4);
    float diff = max(dot(N, L), 0.0);

    // Shadow map (PCF 3x3, normal offset + slope-scaled bias).
    float visibility = 1.0;
    {
        float3 wp = in.worldPos + N * 0.18; // normal offset anti-acne
        float4 lp = f.lightViewProj * float4(wp, 1.0);
        float3 lpos = lp.xyz / lp.w;
        float2 suv = float2(lpos.x * 0.5 + 0.5, 0.5 - lpos.y * 0.5);
        if (all(suv > 0.0) && all(suv < 1.0) && lpos.z < 1.0) {
            float bias = 0.0007 + 0.002 * (1.0 - diff);
            float texel = 1.0 / shadowTex.get_width();
            float sum = 0.0;
            for (int ix = -1; ix <= 1; ix++) {
                for (int iy = -1; iy <= 1; iy++) {
                    float sz = shadowTex.sample(smp, suv + float2(float(ix), float(iy)) * texel).x;
                    sum += (sz > lpos.z - bias) ? 1.0 : 0.0;
                }
            }
            visibility = sum / 9.0;
        }
    }
    float hemi = N.y * 0.5 + 0.5;
    float3 amb = mix(float3(0.20, 0.18, 0.26), float3(0.38, 0.42, 0.55), hemi);
    float4 albedo = baseColorTex.sample(materialSampler, in.uv);
    float3 base = d.baseColor.rgb * in.vColor.rgb * albedo.rgb;

    // Micro-detalhe procedural (terreno/rocha) — textura gerada no shader.
    float det = vnoise(in.worldPos * float3(0.35, 0.35, 0.35)) * 0.6
              + vnoise(in.worldPos * float3(1.3, 1.3, 1.3)) * 0.4;
    base *= 1.0 + d.params2.x * (det - 0.5) * 0.6;

    float3 sun = float3(1.0, 0.95, 0.85);
    float3 lit = base * (amb + diff * sun * 0.95 * visibility);

    // Especular Blinn-Phong + rim light (visual "Wii").
    float3 HV = L + V;
    float3 H = HV / max(length(HV), 1e-4); // evita NaN quando V ~= -L
    lit += sun * pow(max(dot(N, H), 0.0), max(1.0, d.params2.z)) * d.params2.y * (0.15 + 0.85 * diff) * visibility;
    float rim = pow(1.0 - max(dot(N, V), 0.0), 3.0);
    lit += rim * d.params2.w * float3(0.35, 0.5, 0.8) * (0.4 + 0.6 * visibility);

    lit += base * d.params.x;                       // auto-emissão (tiros, brilhos)
    lit = mix(lit, float3(1.2), clamp(d.params.y, 0.0, 1.0)); // flash de dano
    float noFog = d.params.z;
    float fogF = (1.0 - exp(-pow(in.viewDist * f.fogColor_density.w, 2.0))) * (1.0 - noFog);
    lit = mix(lit, f.fogColor_density.rgb, clamp(fogF, 0.0, 1.0));
    // Higienização anti-NaN: um pixel NaN viraria um bloco preto após o bloom.
    if (any(isnan(lit)) || any(isinf(lit))) { lit = float3(0.02, 0.02, 0.05); }
    return float4(lit, d.baseColor.a * in.vColor.a * albedo.a * d.params.w);
}

// ---------------- Shadow map (depth-only) ----------------

struct ShadowOut {
    float4 pos [[position]];
};

vertex ShadowOut vs_shadow(uint vid [[vertex_id]],
                           device const Vertex* vertices [[buffer(0)]],
                           constant FrameUniforms& f [[buffer(1)]],
                           constant DrawUniforms& d [[buffer(2)]],
                           device const uint* indices [[buffer(3)]]) {
    Vertex v = vertices[indices[vid]];
    ShadowOut o;
    o.pos = f.lightViewProj * d.model * float4(v.p.xyz, 1.0);
    return o;
}

// ---------------- Céu procedural (triângulo fullscreen) ----------------

struct SkyOut {
    float4 pos [[position]];
};

vertex SkyOut vs_sky(uint vid [[vertex_id]]) {
    float2 p = float2(0);
    if (vid == 0) p = float2(-1, -1);
    else if (vid == 1) p = float2(3, -1);
    else p = float2(-1, 3);
    SkyOut o;
    o.pos = float4(p, 0.9999995, 1.0);
    return o;
}

fragment float4 fs_sky(SkyOut in [[stage_in]],
                       constant FrameUniforms& f [[buffer(1)]]) {
    float2 res = float2(f.lightDir_resX.w, f.misc.x);
    float2 uv = in.pos.xy / res;
    float2 ndc = float2(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0);
    float4 wp = f.invViewProj * float4(ndc, 0.5, 1.0);
    float3 dir = normalize(wp.xyz / wp.w - f.cameraPos_time.xyz);
    float t = f.cameraPos_time.w;

    // Gradiente vertical: espaço profundo -> horizonte.
    float horiz = pow(1.0 - clamp(dir.y, 0.0, 1.0), 3.0);
    float3 col = mix(float3(0.012, 0.015, 0.06), float3(0.10, 0.16, 0.34), horiz);
    col = mix(col, float3(0.02, 0.02, 0.08), pow(clamp(-dir.y, 0.0, 1.0), 1.5));

    // Nebulosa suave (2 oitavas de value noise).
    float neb = vnoise(dir * 3.0 + 7.3) * 0.65 + vnoise(dir * 7.0 + 2.1) * 0.35;
    neb = smoothstep(0.45, 0.95, neb);
    col += neb * float3(0.16, 0.06, 0.24) * (0.35 + 0.65 * horiz);
    col += neb * float3(0.02, 0.12, 0.16) * 0.6;

    // Sol: disco + halo.
    float3 sunDir = normalize(float3(0.45, 0.38, 0.8));
    float sd = dot(dir, sunDir);
    float disc = smoothstep(0.99955, 0.99985, sd);
    float halo = pow(max(sd, 0.0), 90.0) * 0.5 + pow(max(sd, 0.0), 8.0) * 0.10;
    col += disc * float3(1.0, 0.95, 0.80) * 2.2 + halo * float3(1.0, 0.75, 0.45);

    // Planeta bandeado com terminador.
    float3 pDir = normalize(float3(-0.55, 0.30, 0.72));
    float pd = dot(dir, pDir);
    float pRad = 0.99835; // cos do raio angular
    float inDisc = smoothstep(pRad - 0.00012, pRad + 0.00012, pd);
    if (inDisc > 0.001) {
        float3 local = normalize(dir - pDir * pd);
        float bands = vnoise(dir * 90.0) * 0.25 + 0.75;
        float3 pcol = mix(float3(0.35, 0.22, 0.42), float3(0.62, 0.42, 0.55), bands);
        float shade = clamp(dot(dir, sunDir) * 0.5 + 0.62, 0.06, 1.0);
        float rim = pow(1.0 - clamp((pd - pRad) / (1.0 - pRad), 0.0, 1.0), 0.35);
        col = mix(col, pcol * shade + float3(0.25, 0.45, 0.8) * rim * 0.4, inDisc * 0.95);
    }

    // Estrelas em 2 camadas com cintilação.
    float3 g1 = floor(dir * 180.0);
    float s1 = hash13(g1);
    float star1 = smoothstep(0.9985, 1.0, s1) * (0.55 + 0.45 * sin(t * (1.0 + s1 * 6.0) + s1 * 90.0));
    float3 g2 = floor(dir * 420.0 + 13.7);
    float s2 = hash13(g2);
    float star2 = smoothstep(0.9992, 1.0, s2) * (0.4 + 0.6 * sin(t * (2.0 + s2 * 8.0) + s2 * 60.0));
    float starMask = clamp(1.0 - inDisc, 0.0, 1.0);
    col += (star1 * 0.9 + star2 * 0.55) * float3(0.9, 0.95, 1.0) * starMask;

    return float4(col, 1.0);
}

// ---------------- Pós-processamento (bloom/vinheta) ----------------

struct PostOut {
    float4 pos [[position]];
    float2 uv;
};

vertex PostOut vs_post(uint vid [[vertex_id]]) {
    float2 p = (vid == 0) ? float2(-1, -1) : ((vid == 1) ? float2(3, -1) : float2(-1, 3));
    PostOut o;
    o.pos = float4(p, 0.0, 1.0);
    o.uv = float2(p.x * 0.5 + 0.5, 0.5 - p.y * 0.5); // texturas Metal: origem no topo
    return o;
}

fragment float4 fs_bright(PostOut in [[stage_in]],
                          texture2d<float> sceneTex [[texture(0)]],
                          sampler smp [[sampler(0)]]) {
    float3 c = sceneTex.sample(smp, in.uv).rgb;
    float l = dot(c, float3(0.2126, 0.7152, 0.0722));
    float k = max(l - 0.85, 0.0) / max(l, 1e-4);
    return float4(c * k, 1.0);
}

static float4 blur9(texture2d<float> t, sampler s, float2 uv, float2 dir) {
    const float w[5] = {0.227027, 0.1945946, 0.1216216, 0.054054, 0.016216};
    float4 c = t.sample(s, uv) * w[0];
    for (int i = 1; i < 5; i++) {
        c += t.sample(s, uv + dir * float(i)) * w[i];
        c += t.sample(s, uv - dir * float(i)) * w[i];
    }
    return c;
}

fragment float4 fs_blurH(PostOut in [[stage_in]],
                         texture2d<float> src [[texture(0)]],
                         sampler smp [[sampler(0)]]) {
    return blur9(src, smp, in.uv, float2(1.5 / src.get_width(), 0.0));
}

fragment float4 fs_blurV(PostOut in [[stage_in]],
                         texture2d<float> src [[texture(0)]],
                         sampler smp [[sampler(0)]]) {
    return blur9(src, smp, in.uv, float2(0.0, 1.5 / src.get_height()));
}

fragment float4 fs_composite(PostOut in [[stage_in]],
                             texture2d<float> sceneTex [[texture(0)]],
                             texture2d<float> bloomTex [[texture(1)]],
                             sampler smp [[sampler(0)]]) {
    float3 c = sceneTex.sample(smp, in.uv).rgb;
    float3 b = bloomTex.sample(smp, in.uv).rgb;
    if (any(isnan(c)) || any(isinf(c))) { c = float3(0.02, 0.02, 0.05); }
    if (any(isnan(b)) || any(isinf(b))) { b = float3(0.0); }
    c += b * 1.05;
    c = c / (1.0 + c * 0.12);                    // tonemap suave
    float lum = dot(c, float3(0.2126, 0.7152, 0.0722));
    c = mix(float3(lum), c, 1.12);               // saturação
    float2 d = in.uv - 0.5;
    c *= 1.0 - 0.30 * pow(dot(d, d) * 2.2, 1.3); // vinheta
    return float4(c, 1.0);
}
"""#
