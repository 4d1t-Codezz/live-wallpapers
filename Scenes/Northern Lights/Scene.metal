// The aurora is drawn small and soft in the buffer, then placed behind the mountains and in the lake.
constant float shoreline = 0.664; // measured in lake.jpg

float2 plateUV(float2 uv, float aspect, texture2d<float> plate) {
    return coverUV(uv, aspect, plate);
}

float curtain(float2 ground, float time) {
    float2 warp = float2(noise2(ground * 0.55 + float2(time * 0.018, 3)),
                         noise2(ground * 0.55 + float2(9, -time * 0.015))) - 0.5;
    float2 q = ground + warp * 2.6;
    float field = noise2(q * float2(0.34, 0.80) + float2(time * 0.012, 0)) * 0.72
                + noise2(q * float2(0.9, 1.7) + float2(-time * 0.021, 5)) * 0.28;
    // Curtains follow one level line of a smooth field, so they stay thin, connected and winding.
    float line = exp(-pow((field - 0.50) / 0.021, 2.0)) * 1.55 + 0.13 * exp(-pow((field - 0.50) / 0.10, 2.0));
    float rays = 0.20 + 1.25 * pow(noise2(float2(q.x * 7.5 + q.y * 3.0 + time * 0.16, time * 0.11)), 1.5);
    float patches = smoothstep(0.16, 0.56, noise2(ground * 0.23 + float2(-time * 0.013, time * 0.009)));
    return line * rays * patches;
}

fragment float4 sceneBuffer(SceneVertex in [[stage_in]], constant Scene &scene [[buffer(0)]],
                            texture2d<float> plate [[texture(0)]], texture2d<float> last [[texture(7)]]) {
    float2 uv = plateUV(in.uv, scene.aspect, plate);
    float elevation = shoreline - uv.y;
    if (elevation < 0.0) return float4(0);
    float2 p = in.uv * float2(scene.aspect, 1);
    float2 pull = p - scene.drift;
    p -= pull * exp(-dot(pull, pull) * 9) * 0.22 * (0.25 + 0.75 * scene.energy);
    elevation = shoreline - p.y;
    float3 ray = normalize(float3((p.x - scene.aspect * 0.5) * 1.15, elevation * 1.15 + 0.10, 1));

    const int layers = 52;
    float jitter = hash21(in.position.xy + fract(scene.time * 7.3) * 91);
    float3 light = float3(0);
    for (int i = 0; i < layers; ++i) {
        float h = (float(i) + jitter) / float(layers);
        float altitude = 0.95 + 1.15 * h;
        float2 ground = ray.xz / ray.y * altitude;
        float distance = length(ground);
        float density = curtain(ground, scene.time) * exp(-distance * 0.085);
        float3 color = mix(float3(0.10, 1.0, 0.42), float3(0.12, 0.74, 0.66), smoothstep(0.10, 0.45, h));
        color = mix(color, float3(0.52, 0.22, 0.78), smoothstep(0.38, 0.92, h));
        color = mix(float3(0.62, 0.36, 0.55), color, smoothstep(0.0, 0.05, h));
        light += color * density * smoothstep(0.0, 0.05, h) * exp(-h * 2.5);
    }
    light *= 8.4 / float(layers);
    float3 before = last.sample(imageSampler, in.uv).rgb;
    return float4(mix(before, light, scene.time < 0.2 ? 1.0 : 0.14), 1);
}

fragment float4 sceneImage(SceneVertex in [[stage_in]], constant Scene &scene [[buffer(0)]],
                           texture2d<float> plate [[texture(0)]], texture2d<float> skyMask [[texture(1)]],
                           texture2d<float> aurora [[texture(7)]]) {
    float2 uv = plateUV(in.uv, scene.aspect, plate);
    float2 toScreen = float2(length(dfdx(in.uv)) / max(length(dfdx(uv)), 1e-6),
                             length(dfdy(in.uv)) / max(length(dfdy(uv)), 1e-6));
    float time = scene.time;
    float3 color;
    float3 ambient = (aurora.sample(imageSampler, float2(0.2, 0.22)).rgb + aurora.sample(imageSampler, float2(0.4, 0.30)).rgb
                    + aurora.sample(imageSampler, float2(0.6, 0.22)).rgb + aurora.sample(imageSampler, float2(0.8, 0.30)).rgb) * 0.25;
    if (uv.y < shoreline) {
        color = plate.sample(imageSampler, uv).rgb;
        color *= color;
        float sky = skyMask.sample(imageSampler, uv).r;
        float star = smoothstep(0.015, 0.11, dot(color, float3(0.33)));
        float twinkle = 0.72 + 0.55 * noise2(float2(hash21(floor(uv * 420)) * 90, time * 1.3));
        float3 light = aurora.sample(imageSampler, in.uv).rgb;
        float3 night = color * mix(1.0, 1.9 * twinkle, star) + light * light * 0.32 + light * 0.30;
        // Snow facing the sky picks up its color.
        float3 above = aurora.sample(imageSampler, float2(in.uv.x, in.uv.y * 0.62)).rgb;
        float3 land = color * (float3(0.27, 0.33, 0.42) + ambient * 1.7 + above * 1.15);
        color = mix(land, night, sky);
    } else {
        float depth = (uv.y - shoreline) / (1 - shoreline);
        float2 p = float2(uv.x * scene.aspect, depth);
        float perspective = 1 / (0.045 + depth);
        float2 wave = float2(noise2(float2(p.x * 9 * (0.4 + perspective * 0.12) + time * 0.12, perspective * 7 + time * 0.36)),
                             noise2(float2(p.x * 5 - time * 0.10, perspective * 11 - time * 0.52))) - 0.5;
        float2 toCursor = in.uv * float2(scene.aspect, 1) - scene.cursor;
        float touch = exp(-dot(toCursor * float2(1, 2.2), toCursor * float2(1, 2.2)) * 55) * scene.energy;
        wave += touch * sin(length(toCursor * float2(1, 2.2)) * 130 - time * 9) * 0.55;
        float2 ripple = wave * float2(0.0035, 0.010) * (0.35 + depth);
        color = plate.sample(imageSampler, uv + ripple).rgb;
        color *= color;
        float2 mirrored = float2(uv.x + ripple.x * 2, 2 * shoreline - uv.y + ripple.y * 2.2);
        float3 light = float3(0);
        float open = 0;
        // Small waves stretch a reflection vertically.
        float scatter = hash21(in.position.xy) - 0.5;
        for (int i = -5; i <= 5; ++i) {
            float2 at = mirrored + float2(0, (float(i) + scatter) * 0.0085 * (0.5 + depth * 1.6));
            light += aurora.sample(imageSampler, (at - uv) * toScreen + in.uv).rgb / 11;
            open += skyMask.sample(imageSampler, at).r / 11;
        }
        float mirror = mix(0.80, 0.46, depth);
        color = color * (float3(0.34, 0.40, 0.50) + ambient * 1.6) + (light * light * 0.32 + light * 0.30) * open * mirror;
    }
    return finish(sqrt(filmic(color * 1.55)), in.position.xy, scene);
}
