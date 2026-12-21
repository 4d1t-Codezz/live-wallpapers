// Light paths are integrated around a non-rotating black hole. Lengths are in Schwarzschild radii.
constant float innerEdge = 2.7;
constant float outerEdge = 11.5;

float3 starLayer(float3 direction, float scale, float density, float size) {
    float3 cell = floor(direction * scale);
    float3 light = float3(0);
    float3 seed = hash33(cell);
    if (seed.x < density) {
        float3 center = normalize(cell + 0.25 + 0.5 * hash33(cell + 7.7));
        float spread = length(direction - center) * scale / size;
        float3 tint = mix(float3(1.0, 0.78, 0.58), float3(0.66, 0.80, 1.0), seed.y);
        light = tint * exp(-spread * spread) * (0.25 + 1.6 * pow(seed.z, 6.0));
    }
    return light;
}

float3 deepSky(float3 direction) {
    float3 color = starLayer(direction, 90, 0.075, 0.13) * 0.9 + starLayer(direction, 170, 0.09, 0.17) * 0.45;
    float band = exp(-pow(dot(direction, normalize(float3(0.32, 0.86, 0.39))) * 2.9, 2.0));
    float dust = noise3(direction * 4.1) * 0.55 + noise3(direction * 9.3 + 4) * 0.29 + noise3(direction * 21.0) * 0.16;
    color += band * smoothstep(0.33, 0.86, dust) * mix(float3(0.070, 0.082, 0.140), float3(0.150, 0.098, 0.080), dust);
    return color;
}

float gasTexture(float radius, float angle, float seed) {
    // Sampling around a circle in noise space avoids a seam where the angle wraps.
    float2 around = float2(cos(angle), sin(angle));
    float coarse = noise3(float3(around * 2.3, radius * 1.7 + seed));
    float streaks = noise3(float3(around * 4.4 + 9, radius * 6.5 + seed));
    float fine = noise3(float3(around * 8.0 + 3, radius * 17.0 + seed));
    return coarse * 0.46 + streaks * 0.34 + fine * 0.20;
}

// Inner gas orbits faster, which would wind the pattern up forever. Two copies that
// restart at different times are cross-faded so the shear never builds up.
float orbitingGas(float radius, float angle, float time) {
    const float period = 26;
    float speed = 5.0 / pow(radius, 1.5);
    float a = fract(time / period), b = fract(time / period + 0.5);
    float first = gasTexture(radius, angle - speed * (a - 0.5) * period, floor(time / period) * 3.1);
    float second = gasTexture(radius, angle - speed * (b - 0.5) * period, floor(time / period + 0.5) * 3.1 + 40);
    return mix(first, second, abs(a * 2 - 1));
}

float4 disk(float3 position, float3 direction, float time) {
    float radius = length(position.xz);
    if (radius < innerEdge || radius > outerEdge) return float4(0);
    float angle = atan2(position.z, position.x);
    float gas = orbitingGas(radius, angle, time);
    float span = (radius - innerEdge) / (outerEdge - innerEdge);
    float edge = smoothstep(0.0, 0.045, span) * pow(1 - span, 1.35);
    float density = edge * smoothstep(0.20, 0.78, gas + 0.22 * (1 - span));

    // Gas moving toward the viewer looks brighter and hotter. The effect is softened from the
    // physical value, which would leave one side of the disk nearly black.
    float3 orbit = normalize(float3(-position.z, 0, position.x));
    float beta = 0.60 / sqrt(max(radius - 1.0, 0.6));
    float shift = sqrt(1 - beta * beta) / (1 + beta * dot(orbit, direction));
    shift *= sqrt(1 - 1 / radius);
    float heat = pow(innerEdge / radius, 0.72) * shift;
    float3 ember = float3(0.95, 0.20, 0.035), amber = float3(1.0, 0.52, 0.18), white = float3(1.0, 0.90, 0.76);
    float3 color = mix(ember, amber, smoothstep(0.24, 0.55, heat));
    color = mix(color, white, smoothstep(0.52, 1.0, heat));
    return float4(color * density * 3.4 * pow(heat, 1.7) * pow(shift, 1.2), saturate(density * 1.25));
}

fragment float4 sceneImage(SceneVertex in [[stage_in]], constant Scene &scene [[buffer(0)]]) {
    float2 screen = float2((in.uv.x - 0.5) * scene.aspect, 0.5 - in.uv.y);
    screen = rotate(screen, 0.30);
    float2 look = (scene.drift - float2(scene.aspect * 0.5, 0.5)) * float2(0.20, 0.13);
    float yaw = look.x + scene.time * 0.004;
    float tilt = 0.135 + look.y + 0.018 * sin(scene.time * 0.061);

    float distance = 21;
    float3 eye = distance * float3(sin(yaw) * cos(tilt), sin(tilt), cos(yaw) * cos(tilt));
    float3 forward = normalize(-eye);
    float3 right = normalize(cross(forward, float3(0, 1, 0)));
    float3 up = cross(right, forward);
    float3 velocity = normalize(forward + (screen.x * right + screen.y * up) * 1.02);
    float3 position = eye;
    float3 momentum = cross(position, velocity);
    float angular = dot(momentum, momentum);

    float3 color = float3(0);
    float clear = 1;
    float nearest = 100;
    bool captured = false;
    int crossings = 0;
    for (int i = 0; i < 150; ++i) {
        float r2 = dot(position, position);
        float r = sqrt(r2);
        nearest = min(nearest, r);
        if (r < 1.0) { captured = true; break; }
        if (r > distance + 2 && dot(position, velocity) > 0) break;
        float step = clamp(r * 0.105, 0.035, 1.6);
        float3 pull = -1.5 * angular * position / (r2 * r2 * r);
        float3 middle = velocity + pull * step * 0.5;
        float3 next = position + middle * step;
        float n2 = dot(next, next);
        velocity = middle - 1.5 * angular * next / (n2 * n2 * sqrt(n2)) * step * 0.5;

        // Third and later images of the disk are thinner than a pixel and would only shimmer.
        if (position.y * next.y < 0 && ++crossings <= 2) {
            float3 crossing = mix(position, next, position.y / (position.y - next.y));
            float4 gas = disk(crossing, normalize(velocity), scene.time);
            color += clear * gas.rgb;
            clear *= 1 - gas.a * 0.88;
            if (clear < 0.02) break;
        }
        // A thin halo of scattered light around the disk stands in for bloom.
        float ring = length(position.xz);
        float haze = exp(-abs(position.y) * 2.6) * smoothstep(1.6, 3.4, ring) * exp(-max(0.0, ring - 3.2) * 0.42);
        color += clear * haze * step * float3(0.058, 0.024, 0.0085);
        position = next;
    }
    if (!captured) {
        color += clear * deepSky(normalize(velocity)) * smoothstep(1.45, 2.4, nearest);
        // Light that circled the hole piles up in a thin ring just outside the shadow.
        float ring = (nearest - 1.56) / 0.085;
        color += clear * exp(-ring * ring) * float3(1.0, 0.62, 0.34) * 0.20;
    }
    float2 corner = (in.uv - 0.5) * float2(1.1, 1.0);
    color *= 1 - dot(corner, corner) * 0.55;
    return finish(filmic(color * 0.92), in.position.xy, scene);
}
