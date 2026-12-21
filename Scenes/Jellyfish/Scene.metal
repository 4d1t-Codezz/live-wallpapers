// Every bell is a tilted 3D shell. A ray through a pixel meets its far and near walls,
// and the walls are thin tissue that looks brightest where it is seen edge-on.
constant int jellyCount = 8;
constant int tentacleCount = 18;

struct Jelly {
    float2 center;
    float scale;
    float angle;
    float tilt;
    float beat;     // 0 relaxed, 1 contracted
    float phase;
    float distance; // 0 near, 1 far
    float3 tint;
};

Jelly jelly(int index, constant Scene &scene) {
    float seed = float(index);
    float4 random = float4(hash11(seed + 1.3), hash11(seed + 7.9), hash11(seed + 15.1), hash11(seed + 23.7));
    Jelly body;
    // The first ones drawn are the farthest away.
    body.distance = 1 - (seed + 0.5) / float(jellyCount);
    body.distance = saturate(body.distance * 1.15 - 0.10);
    body.scale = mix(0.150, 0.030, pow(body.distance, 0.62)) * (0.88 + 0.24 * random.x);
    float rate = mix(1.5, 2.1, body.distance) * (0.88 + 0.24 * random.y);
    body.phase = scene.time * rate + random.z * 40;
    // A quick squeeze followed by a slow relaxation.
    float cycle = 0.5 + 0.5 * sin(body.phase + 0.55 * sin(body.phase));
    body.beat = cycle * cycle * (3 - 2 * cycle);

    float reach = 1.35 + body.scale * 7.5;
    float climb = scene.time * mix(0.0115, 0.0050, body.distance) + random.w + seed * 0.381;
    float lift = fract(climb);
    float lane = fract(seed * 0.618 + 0.21 + floor(climb) * 0.381);
    float2 position = float2(mix(0.07, 0.93, lane) * scene.aspect,
                             1.0 + body.scale * 2.0 - lift * reach);
    // Each squeeze pushes the animal forward, then it coasts.
    position.y += 0.085 * body.scale * cos(body.phase - 0.5);
    float sway = scene.time * (0.11 + 0.05 * random.x) + random.y * 6.3;
    position.x += 0.050 * sin(sway) * (1.3 - body.distance);
    body.angle = 0.24 * cos(sway) + (random.z - 0.5) * 0.55;

    float2 away = position - scene.drift;
    float near = exp(-dot(away, away) * 11) * (0.30 + 0.70 * scene.energy) * (1 - 0.7 * body.distance);
    float2 direction = away / max(length(away), 0.02);
    position += direction * near * 0.105;
    body.angle += direction.x * near * 0.42;
    body.center = position;
    body.tilt = 0.30 + 0.24 * sin(sway * 0.7 + 2) + 0.10 * random.w;
    float3 rose = float3(1.0, 0.50, 0.56), amber = float3(1.0, 0.67, 0.42), ice = float3(0.52, 0.80, 1.0);
    body.tint = random.x < 0.40 ? rose : (random.x < 0.68 ? amber : ice);
    return body;
}

struct Wall {
    float3 light;
    float cover;
};

// One crossing of the shell. `point` is (across, toward the viewer, along the axis).
Wall bellWall(float3 point, float radius, float height, Jelly body, float tiltSin, float tiltCos, bool back) {
    Wall wall = {float3(0), 0};
    float around = atan2(point.y, point.x);
    float up = point.z / height;
    float lappets = 0.030 * cos(around * 16) + 0.014 * sin(around * 5 + body.phase * 0.5);
    float rim = up - lappets;
    float inside = smoothstep(-0.012, 0.020, rim);
    if (inside <= 0) return wall;

    float3 normal = normalize(float3(point.xy / (radius * radius), point.z / (height * height)));
    float facing = abs(normal.y * tiltCos + normal.z * tiltSin);
    float edge = pow(1 - facing, 2.3);
    float canals = pow(0.5 + 0.5 * cos(around * 16), 10) * smoothstep(0.90, 0.30, up);
    float fineLines = pow(0.5 + 0.5 * cos(around * 64 + 3 * noise2(point.xz * 9)), 4) * smoothstep(0.62, 0.05, up);
    float freckles = smoothstep(0.60, 0.80, noise3(point * 15 + body.scale * 90));
    float margin = exp(-rim * 17);

    float3 water = float3(0.30, 0.62, 0.86);
    float3 tissue = mix(water, body.tint, 0.50 + 0.30 * margin);
    float light = 0.34 + 0.66 * saturate(normal.z * 0.75 + 0.32);
    wall.light = tissue * light * (0.055 + 0.80 * edge + 0.17 * canals + 0.07 * fineLines + 0.07 * freckles)
               + body.tint * margin * (0.26 + 0.18 * body.beat);
    float highlight = pow(saturate(dot(normal, normalize(float3(-0.38, 0.52, 0.76)))), 42);
    if (!back) wall.light += float3(0.70, 0.90, 1.0) * highlight * 0.30;
    wall.cover = saturate(0.09 + 0.50 * edge + 0.13 * canals + 0.20 * margin);
    // Fade the last sliver of the outline, where a real edge scatters into the water.
    float outline = smoothstep(0.0, 0.17, facing);
    wall.light *= inside * outline * 1.22;
    wall.cover *= inside * outline;
    return wall;
}

// The two depths where a ray meets the shell, or none.
bool shellHits(float2 q, float radius, float height, float tiltSin, float tiltCos, thread float2 &depths) {
    float r2 = 1 / (radius * radius), h2 = 1 / (height * height);
    float a = tiltCos * tiltCos * r2 + tiltSin * tiltSin * h2;
    float b = q.y * tiltSin * tiltCos * (h2 - r2);
    float c = q.x * q.x * r2 + q.y * q.y * (tiltSin * tiltSin * r2 + tiltCos * tiltCos * h2) - 1;
    float under = b * b - a * c;
    if (under <= 0) return false;
    float root = sqrt(under);
    depths = float2(-b - root, -b + root) / a;
    return true;
}

float3 shellPoint(float2 q, float depth, float tiltSin, float tiltCos) {
    return float3(q.x, depth * tiltCos - q.y * tiltSin, q.y * tiltCos + depth * tiltSin);
}

void cover(thread float3 &color, float3 light, float amount, float haze) {
    color = color * (1 - amount * haze) + light * haze;
}

float3 drawJelly(float3 color, float2 p, Jelly body, float pixel) {
    float2 q = rotate(p - body.center, -body.angle) / body.scale;
    q.y = -q.y;
    if (abs(q.x) > 1.9 || q.y > 1.35 || q.y < -5.6) return color;
    float haze = mix(1.0, 0.26, pow(body.distance, 0.75));
    float soft = pixel / body.scale;
    float radius = mix(1.02, 0.76, body.beat);
    float height = mix(0.80, 1.00, body.beat);
    float tiltSin = sin(body.tilt), tiltCos = cos(body.tilt);

    // A soft glow in the surrounding water.
    float2 halo = q - float2(0, 0.25);
    color += body.tint * max(0.0, exp(-dot(halo, halo) * 1.9) - 0.12) * 0.075 * haze * (0.75 + 0.45 * body.beat);

    float2 hits;
    bool bell = shellHits(q, radius, height, tiltSin, tiltCos, hits);
    if (bell) {
        Wall far = bellWall(shellPoint(q, hits.x, tiltSin, tiltCos), radius, height, body, tiltSin, tiltCos, true);
        cover(color, far.light * 0.72, far.cover * 0.7, haze);
    }

    float drop = -q.y;
    if (drop > -0.45) {
        for (int i = 0; i < tentacleCount; ++i) {
            float seed = float(i) + body.scale * 1000;
            float around = (float(i) + 0.35 * hash11(seed)) / float(tentacleCount) * 2 * M_PI_F;
            float2 root = float2(cos(around) * radius, sin(around) * radius * tiltSin) * 0.97;
            float along = drop - root.y;
            float reach = 2.5 + 2.7 * hash11(seed + 3.1);
            if (along < 0 || along > reach) continue;
            float s = along / reach;
            // Bends travel down the tentacle, and each squeeze arrives later toward the tip.
            float wave = sin(along * 1.55 - body.phase * 0.62 + around * 1.7) * 0.17
                       + sin(along * 3.7 - body.phase * 0.95 + seed) * 0.045;
            float pull = -0.16 * sin(body.phase - along * 1.1) * cos(around);
            float x = root.x * mix(1.0, 0.62, s) + (wave + pull) * smoothstep(0.0, 1.4, along);
            float slope = 0.264 * cos(along * 1.55 - body.phase * 0.62 + around * 1.7);
            float gap = abs(q.x - x) / sqrt(1 + slope * slope);
            float width = mix(0.016, 0.005, s);
            float strand = width / max(width, soft) * exp(-pow(gap / max(width, soft), 2.0));
            float beads = 0.72 + 0.28 * sin(along * 46 + seed);
            float depth = 0.55 + 0.45 * sin(around);
            float glow = exp(-gap * 17) * 0.035;
            color += mix(float3(0.46, 0.74, 0.95), body.tint, 0.62) * (strand * beads * 0.52 + glow)
                   * depth * pow(1 - s, 0.75) * haze;
        }

        for (int i = 0; i < 4; ++i) {
            float seed = float(i) * 2.4 + body.scale * 300;
            float reach = 2.3 + 0.75 * hash11(seed + 5);
            float along = drop + 0.30;
            if (along < 0 || along > reach) continue;
            float s = along / reach;
            float x = (float(i) - 1.5) * 0.135 * (1 + s * 0.9)
                    + (0.20 * sin(along * 1.75 - body.phase * 0.55 + seed) + 0.07 * sin(along * 4.3 - body.phase * 0.8 + seed * 2))
                    * smoothstep(0.1, 1.7, along);
            float frill = noise2(float2(along * 6.5 - body.phase * 0.22, seed)) * 0.6
                        + noise2(float2(along * 17.0 - body.phase * 0.30, seed + 9)) * 0.4;
            float width = (0.055 + 0.150 * frill) * sin(M_PI_F * pow(s, 0.48)) + 0.006;
            float side = (q.x - x) / width;
            float body2 = 1 - smoothstep(0.72, 1.0 + soft / width, abs(side));
            if (body2 <= 0) continue;
            float folds = noise2(float2(side * 2.6 + seed, along * 9.0 - body.phase * 0.2));
            float lace = 0.16 + 0.60 * pow(folds, 2.2) + 0.42 * smoothstep(0.45, 0.95, abs(side));
            float fade = pow(1 - s, 0.62) * smoothstep(0.0, 0.35, along);
            cover(color, mix(float3(0.80, 0.90, 1.0), body.tint, 0.60) * lace * body2 * fade * 0.40,
                  body2 * fade * (0.10 + 0.22 * lace), haze);
        }
    }

    // Four horseshoe-shaped organs show through the top of the bell.
    float2 inner;
    if (shellHits(q - float2(0, 0.15), radius * 0.54, height * 0.50, tiltSin, tiltCos, inner)) {
        for (int side = 0; side < 2; ++side) {
            float3 point = shellPoint(q - float2(0, 0.15), side == 0 ? inner.x : inner.y, tiltSin, tiltCos);
            if (point.z < 0) continue;
            float reach = length(point.xy) / (radius * 0.54);
            float petal = abs(sin(atan2(point.y, point.x) * 2 + 0.7));
            float loop = exp(-pow((reach - 0.40 - 0.38 * petal) / 0.105, 2.0)) * smoothstep(0.20, 0.55, petal);
            cover(color, body.tint * loop * 0.42 * (0.8 + 0.4 * body.beat), loop * 0.22, haze);
        }
    }
    if (bell) {
        Wall near = bellWall(shellPoint(q, hits.y, tiltSin, tiltCos), radius, height, body, tiltSin, tiltCos, false);
        cover(color, near.light, near.cover, haze);
    }
    return color;
}

float3 water(float2 p, float2 uv, float time, float aspect) {
    float3 color = mix(float3(0.012, 0.105, 0.180), float3(0.002, 0.010, 0.030), smoothstep(-0.10, 0.95, uv.y));
    float2 glow = (uv - float2(0.40, -0.16)) * float2(1.15 * aspect / 1.5, 1.25);
    color += float3(0.030, 0.170, 0.235) * exp(-dot(glow, glow) * 3.4);
    // Shafts of light fan out from a point above the surface.
    float2 source = float2(0.40 * aspect, -0.55);
    float2 ray = p - source;
    float angle = ray.x / ray.y;
    float shafts = noise2(float2(angle * 9 + time * 0.045, time * 0.060)) * 0.6
                 + noise2(float2(angle * 23 - time * 0.060, time * 0.075 + 7)) * 0.4;
    color += float3(0.045, 0.185, 0.230) * pow(shafts, 2.6) * exp(-uv.y * 2.5) * 0.85;
    color *= 0.88 + 0.24 * fbm2(p * 2.1 + float2(time * 0.012, -time * 0.008), 3);
    return color;
}

float marineSnow(float2 p, float time, float scale, float speed, float seed) {
    float2 grid = p * scale + float2(0.35 * sin(time * 0.10 + seed), -time * speed);
    float2 cell = floor(grid);
    float2 random = hash22(cell + seed);
    float2 offset = grid - cell - 0.2 - 0.6 * random;
    offset += 0.10 * float2(sin(time * 0.5 + random.x * 40), cos(time * 0.4 + random.y * 40));
    float size = mix(0.018, 0.050, random.y * random.y);
    return exp(-dot(offset, offset) / (size * size)) * step(0.52, random.x) * random.y;
}

fragment float4 sceneImage(SceneVertex in [[stage_in]], constant Scene &scene [[buffer(0)]]) {
    float2 p = in.uv * float2(scene.aspect, 1);
    float3 color = water(p, in.uv, scene.time, scene.aspect);
    float pixel = 1.1 / scene.resolution.y;
    color += float3(0.18, 0.34, 0.40) * marineSnow(p, scene.time, 26, 0.07, 3) * 0.42;
    for (int i = 0; i < jellyCount; ++i) color = drawJelly(color, p, jelly(i, scene), pixel);
    color += float3(0.34, 0.52, 0.58) * marineSnow(p + scene.drift * 0.015, scene.time, 11, 0.055, 11) * 0.34;
    return finish(1 - exp(-color * 1.55), in.position.xy, scene);
}
