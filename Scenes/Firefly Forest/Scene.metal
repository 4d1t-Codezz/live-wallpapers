constant int fireflyCount = 60;

struct Firefly {
    float2 position;
    float size;
    float glow;
    float distance; // 0 near, 1 far
};

Firefly firefly(int index, constant Scene &scene) {
    float seed = float(index);
    float2 a = hash22(float2(seed, 3.7)), b = hash22(float2(seed, 91.3));
    Firefly fly;
    fly.distance = pow(b.x, 0.75);
    float time = scene.time;
    // Far insects stay near the clearing, where the photo is hazy.
    float2 home = float2(mix(a.x, 0.50 + (a.x - 0.5) * 0.42, fly.distance), mix(mix(0.40, 0.92, a.y), mix(0.42, 0.62, a.y), fly.distance));
    float2 position = home * float2(scene.aspect, 1);
    float pace = 0.10 + 0.10 * b.y;
    float roam = mix(0.120, 0.035, fly.distance);
    position += roam * float2(sin(time * pace + a.x * 40) + 0.45 * sin(time * pace * 2.7 + b.x * 30),
                              0.62 * cos(time * pace * 1.2 + a.y * 40) + 0.35 * sin(time * pace * 3.1 + b.y * 30));
    float2 toCursor = scene.drift - position;
    float gap = length(toCursor);
    float draw = exp(-gap * gap * 5.5) * (0.22 + 0.78 * scene.energy) * mix(0.62, 0.25, fly.distance);
    // They gather in a loose ring instead of landing on the pointer.
    float2 orbit = 0.055 * float2(cos(time * 0.55 + seed * 2.4), sin(time * 0.62 + seed * 2.4)) * (0.6 + b.y);
    position += (toCursor + orbit) * draw;
    fly.position = position;
    fly.size = mix(0.0034, 0.0011, fly.distance) * (0.8 + 0.4 * a.y);
    // A quick rise and a slow fade, then a dark pause.
    float beat = fract(time * (0.105 + 0.075 * b.y) + a.x * 7.7 + b.x * 3.1);
    fly.glow = smoothstep(0.0, 0.07, beat) * exp(-max(0.0, beat - 0.12) * 4.6) * (1 - smoothstep(0.62, 0.84, beat));
    return fly;
}

// Each column of the buffer is one insect, so its path is worked out once per frame and not per pixel.
// Half floats are too coarse for a position, so row 0 stores it as a coarse part and a remainder.
fragment float4 sceneBuffer(SceneVertex in [[stage_in]], constant Scene &scene [[buffer(0)]]) {
    int2 cell = int2(in.position.xy);
    if (cell.x >= fireflyCount || cell.y > 1) return float4(0);
    Firefly fly = firefly(cell.x, scene);
    float2 coarse = floor(fly.position * 64) / 64;
    return cell.y == 0 ? float4(coarse, (fly.position - coarse) * 64) : float4(fly.size * 64, fly.glow, fly.distance, 0);
}

Firefly storedFirefly(texture2d<float> buffer, int index) {
    float4 place = buffer.read(uint2(index, 0)), look = buffer.read(uint2(index, 1));
    return {place.xy + place.zw / 64, look.x / 64, look.y, look.z};
}

fragment float4 sceneImage(SceneVertex in [[stage_in]], constant Scene &scene [[buffer(0)]],
                           texture2d<float> plate [[texture(0)]], texture2d<float> buffer [[texture(7)]]) {
    float2 p = in.uv * float2(scene.aspect, 1);
    float time = scene.time;
    float2 uv = coverUV((in.uv - 0.5) * 0.975 + 0.5, scene.aspect, plate);
    // Haze makes distant trees pale, so blurred brightness is a usable stand-in for distance.
    float pale = dot(plate.sample(imageSampler, uv, level(4.2)).rgb, float3(0.30, 0.50, 0.20));
    float away = smoothstep(0.09, 0.44, pale);
    float2 look = (scene.drift / float2(scene.aspect, 1) - 0.5) * float2(0.0075, 0.0045);
    uv += look * (1 - away);
    // Low plants stir in the breeze while the trunks stand still.
    float plants = smoothstep(0.55, 0.92, in.uv.y);
    uv += plants * 0.0011 * float2(sin(time * 0.9 + p.x * 17 + p.y * 9), 0.6 * sin(time * 1.1 + p.x * 23));

    float3 color = plate.sample(imageSampler, uv).rgb;
    color *= color;
    color *= 0.93;

    float2 drift = float2(time * 0.013, time * 0.002);
    float fogA = fbm2(p * float2(1.5, 3.1) + drift, 5);
    float fogB = fbm2(p * float2(2.6, 5.4) - drift * 1.7 + 7, 4);
    float band = exp(-pow((in.uv.y - 0.56) / 0.20, 2.0));
    float ground = smoothstep(0.42, 0.72, in.uv.y) * (1 - smoothstep(0.80, 1.05, in.uv.y));
    float fog = smoothstep(0.30, 0.78, fogA) * (band * (0.18 + 0.82 * away) * 0.60 + ground * (0.05 + 0.20 * away))
              + smoothstep(0.40, 0.80, fogB) * ground * (0.03 + 0.14 * away);
    float2 clearing = (in.uv - float2(0.49, 0.36)) * float2(3.2, 2.0);
    float moon = exp(-dot(clearing, clearing));
    float3 mist = mix(float3(0.016, 0.031, 0.047), float3(0.070, 0.112, 0.158), moon);

    float3 lightOnFog = float3(0), sparks = float3(0);
    for (int i = 0; i < fireflyCount; ++i) {
        Firefly fly = storedFirefly(buffer, i);
        if (fly.glow < 0.004) continue;
        float2 d = p - fly.position;
        float r2 = dot(d, d);
        if (r2 > 0.045) continue;
        // Nearer trunks are dark, so a far insect disappears behind them.
        float visible = mix(1.0, smoothstep(0.10, 0.62, away), smoothstep(0.35, 0.75, fly.distance));
        float s2 = fly.size * fly.size;
        float reach = s2 * 70;
        float edge = 1 - smoothstep(0.020, 0.045, r2);
        float3 tint = mix(float3(0.80, 1.0, 0.24), float3(1.0, 0.82, 0.28), hash11(float(i) + 0.5));
        sparks += (exp(-r2 / s2 * 1.1) * float3(1.0, 1.0, 0.74) * 1.7 + tint * exp(-r2 / (s2 * 7)) * 0.42) * fly.glow * visible;
        lightOnFog += tint * fly.glow * visible * edge * reach / (r2 + reach) * 0.17;
    }
    // Leaves and bark close to an insect catch its light.
    color *= 1 + lightOnFog * 11;
    color = mix(color, mist + lightOnFog * 0.10, saturate(fog));
    color += lightOnFog * 0.045 + sparks;
    float2 corner = in.uv - 0.5;
    color *= 1 - dot(corner, corner) * 0.38;
    return finish(sqrt(saturate(color * 1.18)), in.position.xy, scene);
}
