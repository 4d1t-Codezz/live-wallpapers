// Fog on the glass is blurred light. Drops and the cursor clear it, and it slowly comes back.
struct Drops {
    float2 bend;   // how far a drop shifts the view behind it
    float body;
    float trail;
    float shine;
};

float columnFall(float column, float time, float speed) {
    // Drops cling, then slip. The sum always moves down because the sine terms are slower than the drift.
    float seed = hash11(column * 1.7 + 3) * 40;
    return speed * (time + 1.05 * sin(time * 0.62 + seed) + 0.28 * sin(time * 1.13 + seed * 2.3));
}

void addDrop(thread Drops &drops, float2 offset, float radius, float amount) {
    float2 d = offset / radius;
    d.x *= 1 + 0.35 * saturate(-d.y);
    float size = length(d);
    if (size > 1.15) return;
    float body = (1 - smoothstep(0.80, 1.04, size)) * amount;
    if (body <= drops.body * 0.6) return;
    drops.bend = d * (0.45 + 0.55 * size * size);
    drops.body = max(drops.body, body);
    float2 glint = d - float2(-0.30, -0.42);
    drops.shine = exp(-dot(glint, glint) * 15) * body;
}

void slidingDrops(thread Drops &drops, float2 p, float time, float columns, float speed, float radius, float seed) {
    float width = 1 / columns, height = width * 7.5;
    float column = floor(p.x / width);
    float shift = hash11(column + seed * 13.1);
    float fallen = p.y - columnFall(column + seed * 31, time, speed * (0.65 + 0.7 * shift)) + shift * height * 5;
    float row = floor(fallen / height);
    float2 random = hash22(float2(column + seed * 7, row));
    if (random.x < 0.36) return;
    float local = fallen - row * height;
    float centerY = height * 0.86;
    float gap = local - centerY;
    // The path belongs to the glass, so the trail stays where the drop has been.
    float path = (0.5 + 0.30 * (random.y - 0.5)) * width
               + width * (0.10 * sin(p.y * 17 + column * 3.7) + 0.05 * sin(p.y * 41 + column));
    float x = p.x - column * width - path;
    float size = radius * (0.65 + 0.55 * random.x);
    addDrop(drops, float2(x, gap), size, 1);

    float above = -gap;
    float reach = height * 0.74;
    if (above > 0 && above < reach) {
        float s = above / reach;
        float half_ = size * mix(0.74, 0.30, s);
        drops.trail = max(drops.trail, (1 - smoothstep(half_ * 0.72, half_, abs(x))) * (1 - s * s));
        float spacing = size * 1.45;
        float bead = floor(p.y / spacing);
        float2 r = hash22(float2(bead, column + seed * 5));
        float beadSize = size * (0.13 + 0.22 * r.x) * (1 - 0.5 * s);
        if (r.y > 0.40 && above > size * 1.3) {
            addDrop(drops, float2(x - (r.x - 0.5) * size * 0.7, p.y - (bead + 0.5) * spacing), beadSize, 1);
        }
    }
}

void restingDrops(thread Drops &drops, float2 p, float time, float scale, float seed) {
    float2 grid = p * scale;
    float2 cell = floor(grid);
    float2 random = hash22(cell + seed);
    float life = fract(time * 0.022 * (0.6 + random.y) + random.x * 9.7);
    float grow = smoothstep(0.0, 0.10, life) * (1 - smoothstep(0.86, 1.0, life));
    float size = (0.09 + 0.23 * random.y * random.y) * sqrt(grow);
    float2 offset = grid - cell - 0.34 - 0.32 * hash22(cell + seed + 9.1);
    offset.x += 0.045 * sin(grid.y * 9 + random.x * 30);
    if (fract(random.x * 17.3) > 0.42) addDrop(drops, offset, size, grow);
}

Drops rain(float2 p, float time) {
    Drops drops = {float2(0), 0, 0, 0};
    restingDrops(drops, p, time, 62, 21);
    restingDrops(drops, p, time, 33, 5);
    slidingDrops(drops, p, time, 15, 0.034, 0.0105, 1);
    slidingDrops(drops, p + float2(0.031, 0), time, 9, 0.052, 0.0165, 2);
    return drops;
}

fragment float4 sceneBuffer(SceneVertex in [[stage_in]], constant Scene &scene [[buffer(0)]],
                            texture2d<float> last [[texture(7)]]) {
    float2 p = in.uv * float2(scene.aspect, 1);
    float clear = last.sample(imageSampler, in.uv).r * exp(-scene.delta * 0.085);
    float2 before = scene.cursor - scene.velocity * scene.delta * 1.5;
    float wipe = 1 - smoothstep(0.020, 0.043, segmentDistance(p, before, scene.cursor)
                                + 0.006 * (noise2(p * 60) - 0.5));
    clear = max(clear, wipe * smoothstep(0.02, 0.12, length(scene.velocity)));
    Drops drops = rain(p, scene.time);
    clear = max(clear, drops.trail * 0.80);
    return float4(clear, 0, 0, 1);
}

// Bright points should bloom into discs, so bright samples count for more.
float3 blurred(texture2d<float> city, float2 uv, float radius, float mip, float aspect) {
    float3 sum = float3(0);
    float total = 0;
    for (int i = 0; i < 22; ++i) {
        float r = sqrt((float(i) + 0.5) / 22) * radius;
        float angle = float(i) * 2.39996;
        float3 sample = city.sample(mirrorSampler, uv + float2(cos(angle) / aspect, sin(angle)) * r, level(mip)).rgb;
        sample *= sample;
        float weight = 1 + 9 * dot(sample, float3(0.3, 0.5, 0.2));
        sum += sample * weight;
        total += weight;
    }
    return sum / total;
}

fragment float4 sceneImage(SceneVertex in [[stage_in]], constant Scene &scene [[buffer(0)]],
                           texture2d<float> city [[texture(0)]], texture2d<float> glass [[texture(7)]]) {
    float2 p = in.uv * float2(scene.aspect, 1);
    float2 parallax = (scene.drift / float2(scene.aspect, 1) - 0.5) * 0.012;
    float2 uv = coverUV((in.uv - 0.5) * 0.94 + 0.5 + parallax, scene.aspect, city);
    float clear = smoothstep(0.05, 0.85, glass.sample(imageSampler, in.uv).r);
    float fog = (1 - clear) * (0.88 + 0.24 * fbm2(p * 2.3 + scene.time * 0.006, 3));

    float3 view = blurred(city, uv, mix(0.0042, 0.026, saturate(fog)), mix(1.2, 3.8, saturate(fog)), scene.aspect);
    float3 breath = float3(0.030, 0.036, 0.047) * (0.75 + 0.5 * (1 - in.uv.y));
    view = mix(view * 1.12, view * 0.84 + breath, saturate(fog));

    Drops drops = rain(p, scene.time);
    if (drops.body > 0.001) {
        // A drop is a tiny wide-angle lens that turns the view upside down.
        float2 lens = uv - drops.bend * float2(0.15 / scene.aspect, 0.20);
        float3 inside = city.sample(mirrorSampler, lens, level(2.6)).rgb;
        inside *= inside;
        float edge = dot(drops.bend, drops.bend);
        inside = inside * (1.45 - 0.95 * smoothstep(0.25, 1.05, edge)) + view * 0.16;
        inside *= 1 + 0.35 * drops.bend.y;
        inside += drops.shine * float3(0.42, 0.47, 0.55) * 0.55;
        view = mix(view, inside, drops.body);
    }
    float2 corner = in.uv - 0.5;
    view *= 1 - dot(corner, corner) * 0.50;
    return finish(sqrt(saturate(view * 1.12)), in.position.xy, scene);
}
