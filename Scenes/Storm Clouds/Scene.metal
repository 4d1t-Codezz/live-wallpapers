// A sea of cloud, marched at low resolution in the buffer. Alpha keeps how much sky shows through.
constant float cloudTop = 0.0;
constant float cloudBottom = -2.6;
constant int flashCount = 3;

struct Flash {
    float3 position;
    float power;
};

struct Eye {
    float3 origin;
    float3 ray;
};

Eye eye(float2 p, float aspect, float time) {
    float2 screen = float2(p.x - aspect * 0.5, 0.5 - p.y);
    float pitch = -0.215;
    float3 ray = normalize(float3(screen.x, screen.y * cos(pitch) + sin(pitch) * 1.05, cos(pitch) * 1.05 - screen.y * sin(pitch)));
    return {float3(0, 1.45, time * 0.085), ray};
}

float flicker(float age, float seed) {
    if (age < 0) return 0;
    // A few soft pulses. Rapid full-screen strobing would be unpleasant and unsafe to sit in front of.
    float second = 0.40 + 0.22 * hash11(seed), third = second + 0.42 + 0.25 * hash11(seed + 3);
    float light = smoothstep(0.0, 0.05, age) * exp(-age * 5.0);
    light += 0.75 * smoothstep(second, second + 0.06, age) * exp(-max(0.0, age - second) * 4.2);
    light += 0.40 * smoothstep(third, third + 0.08, age) * exp(-max(0.0, age - third) * 3.0);
    return light;
}

Flash flash(int index, constant Scene &scene) {
    Flash result;
    if (index == 0) {
        Eye view = eye(scene.pulse, scene.aspect, scene.time);
        float distance = view.ray.y < -0.03 ? (view.origin.y + 0.55) / -view.ray.y : 14.0;
        result.position = view.origin + view.ray * min(distance, 14.0);
        result.position.y = -0.75;
        result.power = flicker(scene.pulseAge, floor(scene.pulse.x * 91)) * 1.0;
        return result;
    }
    float period = index == 1 ? 7.7 : 12.4;
    float turn = scene.time / period + float(index) * 0.37;
    float seed = floor(turn) * 3.7 + float(index) * 41;
    float age = fract(turn) * period - 2.4 * hash11(seed + 2);
    float depth = mix(3.5, 13.0, hash11(seed + 5));
    result.position = float3((hash11(seed + 8) - 0.5) * depth * 1.35, mix(-1.35, -0.65, hash11(seed + 4)), depth + scene.time * 0.085);
    result.power = flicker(age, seed) * mix(0.55, 1.0, hash11(seed + 6));
    return result;
}

float cloudDensity(float3 p, float time, bool detailed) {
    float3 q = p * float3(0.50, 0.72, 0.50);
    float billow = noise3(q + float3(0, time * 0.010, 0));
    float shape = billow * 0.50 + noise3(q * 2.1 + float3(4, -time * 0.018, 0)) * 0.27;
    if (detailed) {
        shape += noise3(q * 4.6 + float3(0, time * 0.030, 9)) * 0.150 + noise3(q * 10.1 + 3) * 0.080;
    } else {
        shape += 0.115;
    }
    // Towers rise where a broad field is high, so the surface is not a flat sheet.
    float tower = noise3(float3(p.xz * 0.21, 1.7)) * 1.55 - 0.62;
    float height = (p.y - cloudTop - tower * 0.95) * 0.62;
    return saturate((shape - 0.40 - max(0.0, height + 0.42) * 0.80) * 5.2);
}

fragment float4 sceneBuffer(SceneVertex in [[stage_in]], constant Scene &scene [[buffer(0)]],
                            texture2d<float> last [[texture(7)]]) {
    float time = scene.time;
    Eye view = eye(in.uv * float2(scene.aspect, 1), scene.aspect, time);
    Flash flashes[flashCount];
    for (int i = 0; i < flashCount; ++i) flashes[i] = flash(i, scene);
    float3 moon = normalize(float3(-0.52, 0.55, 0.65));
    float ceiling = cloudTop + 1.15;
    float start = 0.6;
    if (view.origin.y > ceiling) {
        if (view.ray.y > -0.004) return float4(0, 0, 0, 1);
        start = (ceiling - view.origin.y) / view.ray.y;
    }
    float end = min(24.0, view.ray.y < 0 ? (cloudBottom - view.origin.y) / view.ray.y : 24.0);
    float jitter = hash21(in.position.xy + fract(time * 3.7) * 73);

    float3 light = float3(0);
    float clear = 1;
    float t = start;
    for (int i = 0; i < 52 && t < end; ++i) {
        float step = 0.085 + t * 0.036;
        float3 p = view.origin + view.ray * (t + step * jitter);
        float density = cloudDensity(p, time, t < 11);
        if (density > 0.01) {
            float shadow = cloudDensity(p + moon * 0.42, time, false) * 1.55;
            float lit = exp(-shadow * 2.3);
            float forward = pow(saturate(dot(view.ray, moon)), 5.0);
            float open = saturate((p.y + 1.35) / 2.1);
            float3 color = float3(0.090, 0.128, 0.215) * lit * (0.62 + 1.5 * forward)
                         + float3(0.010, 0.016, 0.034) * (0.25 + open);
            for (int k = 0; k < flashCount; ++k) {
                if (flashes[k].power < 0.004) continue;
                float gap = length(p - flashes[k].position);
                float glow = exp(-gap * 1.05) / (0.26 + gap * gap * 0.62);
                color += mix(float3(0.36, 0.40, 1.0), float3(0.82, 0.88, 1.0), exp(-gap * 0.9)) * glow * flashes[k].power * 3.6;
            }
            color = mix(float3(0.020, 0.031, 0.060), color, exp(-t * 0.085));
            float opacity = 1 - exp(-density * step * 5.2);
            light += clear * opacity * color;
            clear *= 1 - opacity;
            if (clear < 0.012) break;
        }
        t += step;
    }
    float4 result = float4(light, clear);
    // The camera drifts slowly enough that the last frame can hide the jitter noise.
    return scene.time < 0.2 ? result : mix(last.sample(imageSampler, in.uv), result, 0.30);
}

fragment float4 sceneImage(SceneVertex in [[stage_in]], constant Scene &scene [[buffer(0)]],
                           texture2d<float> clouds [[texture(7)]]) {
    float2 p = in.uv * float2(scene.aspect, 1);
    float2 texel = 0.45 / float2(clouds.get_width(), clouds.get_height());
    float4 cloud = (clouds.sample(imageSampler, in.uv + texel) + clouds.sample(imageSampler, in.uv - texel)
                  + clouds.sample(imageSampler, in.uv + float2(texel.x, -texel.y))
                  + clouds.sample(imageSampler, in.uv + float2(-texel.x, texel.y))) * 0.25;
    float height = saturate(1 - in.uv.y / 0.50);
    float3 sky = mix(float3(0.034, 0.056, 0.104), float3(0.0035, 0.0065, 0.018), pow(height, 0.62));
    float2 grid = p * 118;
    float2 cell = floor(grid);
    float2 random = hash22(cell);
    float2 offset = grid - cell - 0.2 - 0.6 * hash22(cell + 5.5);
    float star = exp(-dot(offset, offset) * mix(190.0, 60.0, random.y * random.y)) * step(0.84, random.x) * pow(random.y, 4.0);
    star *= 0.75 + 0.35 * sin(scene.time * (0.7 + 1.6 * random.x) + random.y * 60);
    sky += star * mix(float3(0.7, 0.8, 1.0), float3(1.0, 0.88, 0.75), hash21(cell + 2)) * smoothstep(0.05, 0.55, height);
    float2 moonAt = float2(scene.aspect * 0.245, 0.135);
    float gap = length(p - moonAt);
    float disc = 1 - smoothstep(0.0215, 0.0232, gap);
    float seas = 0.80 + 0.30 * fbm2((p - moonAt) * 62 + 3, 3);
    sky = mix(sky, float3(0.92, 0.94, 0.98) * seas, disc);
    sky += float3(0.26, 0.33, 0.46) * (0.20 * exp(-gap * 19) + 0.055 * exp(-gap * 4.2)) * (1 - disc);
    float3 color = sky * cloud.a + cloud.rgb;
    return finish(sqrt(filmic(color * 0.92)), in.position.xy, scene);
}
