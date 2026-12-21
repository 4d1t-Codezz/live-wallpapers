// `sea` measures distance offshore from the resting shoreline. It is negative up the beach.
constant float2 seaward = float2(-0.4226, 0.9063);
constant int waveCount = 4;
constant float waveGap = 7.2;

struct Swell {
    float crest;     // offshore position of the front
    float strength;  // foam carried by the front
    float ashore;    // 0 offshore, 1 on the sand
    float age;       // seconds since it reached the sand
};

float2 beachPoint(float2 p, float aspect) {
    float2 q = p - float2(aspect * 0.5, 0.5);
    return float2(dot(q, float2(seaward.y, -seaward.x)), dot(q, seaward) - 0.085);
}

Swell swell(int index, float along, float time) {
    float cycle = waveGap * float(waveCount);
    float turn = time / cycle + float(index) / float(waveCount);
    float seed = floor(turn) * 7.3 + float(index) * 19.7;
    float age = fract(turn) * cycle;
    float lobes = noise2(float2(along * 1.9 + seed, seed)) * 0.62 + noise2(float2(along * 5.2 - seed, seed + 4)) * 0.26
                + noise2(float2(along * 15 + seed * 2, age * 0.12 + seed)) * 0.12;
    float travel = 12.5 + (noise2(float2(along * 1.1 + seed, 2)) - 0.5) * 1.6;
    Swell wave;
    if (age < travel) {
        float s = age / travel;
        wave.crest = 1.02 * pow(1 - s, 0.86) + (lobes - 0.5) * 0.17 * s;
        wave.strength = smoothstep(0.46, 0.80, s + 0.16 * (lobes - 0.5));
        wave.ashore = 0;
        wave.age = 0;
    } else {
        float t = age - travel;
        float reach = 0.085 + 0.33 * lobes * (0.72 + 0.5 * hash11(seed));
        // Water rushes up quickly, stops, then drains back more slowly.
        float up = 1 - pow(saturate(1 - t / 3.1), 2.1);
        float down = pow(saturate((t - 3.0) / 7.4), 1.65);
        wave.crest = (lobes - 0.5) * 0.17 - reach * up + (reach + 0.10) * down;
        wave.strength = 1;
        wave.ashore = 1;
        wave.age = t;
    }
    return wave;
}

// How far the water's edge is past a point. Positive means the point is under water.
float waterReach(float2 beach, float time) {
    float reach = beach.y;
    for (int i = 0; i < waveCount; ++i) {
        Swell wave = swell(i, beach.x, time);
        if (wave.ashore > 0.5) reach = max(reach, beach.y - wave.crest);
    }
    return reach;
}

// Red is how wet the sand is, green is how deep a drawn groove is.
fragment float4 sceneBuffer(SceneVertex in [[stage_in]], constant Scene &scene [[buffer(0)]],
                            texture2d<float> last [[texture(7)]]) {
    float2 p = in.uv * float2(scene.aspect, 1);
    float4 sand = last.sample(imageSampler, in.uv);
    float covered = smoothstep(0.0, 0.008, waterReach(beachPoint(p, scene.aspect), scene.time));
    float wet = max(covered, sand.r - scene.delta * 0.040);
    float2 before = scene.cursor - scene.velocity * scene.delta * 1.4;
    float gap = segmentDistance(p, before, scene.cursor) + 0.0016 * (noise2(p * 170) - 0.5);
    float press = (1 - smoothstep(0.0028, 0.0092, gap)) * smoothstep(0.015, 0.08, length(scene.velocity));
    // Moving water fills a groove in about a second. Wind takes a couple of minutes.
    float groove = max(sand.g, press * (1 - covered));
    groove *= exp(-scene.delta * mix(0.010, 1.9, covered));
    return float4(wet, groove, 0, 1);
}

// Distance to the borders between random cells, which is how foam drains into strands.
float cellEdge(float2 p) {
    float2 cell = floor(p), f = fract(p);
    float first = 8, second = 8;
    for (int y = -1; y <= 1; ++y) for (int x = -1; x <= 1; ++x) {
        float2 g = float2(x, y);
        float2 d = g + 0.12 + 0.76 * hash22(cell + g) - f;
        float size = dot(d, d);
        if (size < first) { second = first; first = size; } else if (size < second) { second = size; }
    }
    return sqrt(second) - sqrt(first);
}

// Strands vary in width and break apart. Even, closed cells would look like netting.
float foamLace(float2 p, float amount) {
    if (amount < 0.01) return 0;
    float2 broad = float2(noise2(p * 7), noise2(p * 7 + 31)) - 0.5;
    float2 small = float2(noise2(p * 29), noise2(p * 29 + 7)) - 0.5;
    float2 q = (p + broad * 0.085 + small * 0.026) * float2(0.82, 1.18);
    float patches = noise2(p * 4.3 + 11) * 0.60 + noise2(p * 12.7 + 3) * 0.40;
    float cover = saturate(amount * 1.30 - patches * 0.62);
    if (cover <= 0) return 0;
    float ragged = noise2(p * 53 + 2);
    float strands = 1 - smoothstep(0.0, 0.05 + 0.50 * cover, cellEdge(q * 25) * (0.55 + 0.9 * ragged));
    float froth = 1 - smoothstep(0.0, 0.10 + 0.72 * cover, cellEdge(q * 71 + 5));
    float solid = smoothstep(0.50, 0.92, cover + 0.22 * (ragged - 0.5));
    float foam = max(max(strands * 0.80, froth * smoothstep(0.06, 0.50, cover) * 0.72), solid);
    return foam * (0.80 + 0.20 * noise2(p * 190)) * smoothstep(0.0, 0.22, cover);
}

float ripples(float2 p, float time) {
    float2 q = p + 0.05 * float2(sin(p.y * 9 + time * 0.5), sin(p.x * 8 - time * 0.4));
    return noise2(q * 11 + float2(time * 0.42, -time * 0.30)) * 0.55 + noise2(q * 25 + float2(-time * 0.55, time * 0.48)) * 0.30
         + noise2(q * 54 + time * 0.6) * 0.05;
}

fragment float4 sceneImage(SceneVertex in [[stage_in]], constant Scene &scene [[buffer(0)]],
                           texture2d<float> plate [[texture(0)]], texture2d<float> buffer [[texture(7)]]) {
    float2 p = in.uv * float2(scene.aspect, 1);
    float time = scene.time;
    float2 beach = beachPoint(p, scene.aspect);

    float reach = beach.y, foam = 0, slopeLight = 0, swash = 0;
    float2 carried = float2(beach.x, beach.y);
    float front = 10;
    for (int i = 0; i < waveCount; ++i) {
        Swell wave = swell(i, beach.x, time);
        float behind = beach.y - wave.crest;
        if (wave.ashore > 0.5) {
            if (behind > reach) { reach = behind; swash = wave.crest; }
            float fresh = exp(-wave.age * 0.30);
            float edge = smoothstep(-0.001, 0.003, behind);
            foam = max(foam, edge * exp(-behind / 0.014) * (0.35 + 0.65 * exp(-wave.age * 0.22)));
            foam = max(foam, edge * exp(-behind / (0.055 + 0.20 * fresh)) * (0.20 + 0.70 * fresh));
            front = min(front, abs(behind));
        } else {
            float width = 0.030 + 0.030 * saturate(wave.crest);
            slopeLight += (exp(-pow((behind + width * 0.8) / width, 2.0)) - 0.8 * exp(-pow((behind - width) / (width * 1.4), 2.0)))
                        * (0.45 + 0.55 * (1 - wave.crest)) * smoothstep(1.05, 0.80, wave.crest);
            float edge = smoothstep(-0.004, 0.004, behind);
            foam = max(foam, edge * wave.strength * (exp(-behind / 0.024) * 0.95 + exp(-behind / 0.115) * 0.50));
        }
    }
    carried.y -= swash * 0.72;
    carried += 0.012 * float2(sin(time * 0.31 + beach.y * 9), cos(time * 0.27 + beach.x * 7));

    float3 state = buffer.sample(imageSampler, in.uv).rgb;
    float2 texel = 1 / float2(buffer.get_width(), buffer.get_height());
    float2 dig = float2(buffer.sample(imageSampler, in.uv + float2(texel.x, 0)).g - buffer.sample(imageSampler, in.uv - float2(texel.x, 0)).g,
                        buffer.sample(imageSampler, in.uv + float2(0, texel.y)).g - buffer.sample(imageSampler, in.uv - float2(0, texel.y)).g);

    float under = smoothstep(0.0, 0.004, reach);
    float depth = max(0.0, reach) * 0.13 + pow(max(0.0, beach.y + 0.02), 1.25) * 1.05;
    depth *= under;
    float surface = ripples(p, time);
    float e = 0.004;
    float2 slope = float2(ripples(p + float2(e, 0), time) - surface, ripples(p + float2(0, e), time) - surface) / e;
    float2 bent = in.uv - slope * 0.00055 * smoothstep(0.0, 0.10, depth) * under;
    float3 sand = plate.sample(imageSampler, coverUV(bent, scene.aspect, plate)).rgb;
    sand *= sand;

    // Grooves are lit from the upper left, like the photo.
    sand *= 1 + clamp(dot(dig, float2(-0.62, -0.78)) * -1.5, -0.50, 0.42) * (1 - under * 0.7);
    sand *= 1 - 0.15 * state.g;
    float wet = saturate(state.r);
    float damp = smoothstep(0.0, 0.75, wet + 0.16 * (fbm2(p * 7, 3) - 0.45));
    float3 wetSand = sand * float3(0.47, 0.43, 0.40);
    float3 ground = mix(sand, wetSand, damp);
    // A film of water left behind mirrors the sky for a few seconds.
    float film = smoothstep(0.80, 1.0, wet) * (1 - under);
    ground = mix(ground, float3(0.42, 0.53, 0.62), film * (0.13 + 0.10 * noise2(p * 5 + 3)));

    float3 absorb = exp(-depth * float3(8.8, 2.05, 1.65));
    float3 deep = mix(float3(0.030, 0.42, 0.44), float3(0.006, 0.145, 0.225), smoothstep(0.05, 0.62, depth));
    float2 c = p * 6.5 + slope * 0.012;
    float light = 1 - abs(2 * noise2(c + float2(time * 0.31, time * 0.17)) - 1);
    light *= 1 - abs(2 * noise2(c * 1.35 + float2(-time * 0.25, time * 0.29) + 8) - 1);
    float caustic = pow(light, 3.2) * smoothstep(0.006, 0.06, depth) * exp(-depth * 5.0);
    float3 water = wetSand * 1.55 * absorb * (1 + caustic * 1.5) + deep * (1 - exp(-depth * 3.4));
    water *= 1 + 0.20 * slopeLight;
    water += float3(0.05, 0.10, 0.11) * max(0.0, slopeLight) * smoothstep(0.02, 0.2, depth);
    float glint = smoothstep(1.6, 6.0, dot(slope, float2(-0.6, -0.8)));
    water += glint * 0.045 * smoothstep(0.01, 0.12, depth);

    float3 color = mix(ground, water, under);
    float lace = foamLace(carried, saturate(foam)) * under;
    color = mix(color, float3(0.90, 0.94, 0.94) * (0.86 + 0.14 * surface), lace * 0.93);
    float contact = exp(-pow((reach + 0.003) / 0.0035, 2.0)) * step(reach, 0.0);
    color *= 1 - 0.28 * contact;
    return finish(sqrt(saturate(color)), in.position.xy, scene);
}
