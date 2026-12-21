#include <metal_stdlib>
using namespace metal;

struct VertexOut {
    float4 position [[position]];
    float2 uv;
};

constexpr sampler detailSampler(address::clamp_to_edge, filter::linear, mip_filter::linear);
constexpr sampler surfaceSampler(address::clamp_to_edge, filter::linear);
constexpr sampler spriteSampler(address::clamp_to_zero, filter::linear, mip_filter::linear);
constant int spineSegments = SPINE_SEGMENTS;
constant int koiStride = 2 + spineSegments + 1;
constant int lilyCount = LILY_COUNT;
constant int lilyStride = 4;
constant int insectCount = INSECT_COUNT;
constant int bedDetailCount = BED_DETAIL_COUNT;
constant int swimmerCount = SWIMMER_COUNT;
constant int dragonflyCount = DRAGONFLY_COUNT;

vertex VertexOut pondVertex(uint id [[vertex_id]]) {
    float2 uv = float2((id << 1) & 2, id & 2);
    return {float4(uv.x * 2 - 1, 1 - uv.y * 2, 0, 1), uv};
}

float2 coverUV(float2 point, float screenAspect, float imageAspect) {
    float2 fill = float2(min(1.0, screenAspect / imageAspect),
                         min(1.0, imageAspect / screenAspect));
    return (point - 0.5) * fill + 0.5;
}

float2 waterSlope(float2 uv, texture2d<float> water) {
    float2 texel = 1.0 / float2(water.get_width(), water.get_height());
    float2 dx = float2(texel.x * 1.35, 0);
    float2 dy = float2(0, texel.y * 1.35);
    return float2(
        water.sample(surfaceSampler, uv + dx).r - water.sample(surfaceSampler, uv - dx).r,
        water.sample(surfaceSampler, uv + dy).r - water.sample(surfaceSampler, uv - dy).r
    ) * (float(water.get_height()) / 2.7);
}

struct Waves {
    float2 slope;
    float caustic;
};

// Waves at different scales share the same surface for refraction, illumination and reflections.
Waves currents(float2 p, float time) {
    float2 shift = float2(sin(p.y * 12.0 - 0.45 * time), sin(p.x * 9.5 - 0.39 * time)) * 0.051;
    p += shift;
    float4 phase = float4(dot(p, float2(17.2, 13.1)) - time * 1.15,
                          dot(p, float2(-8.3, 23.8)) - time * 1.48,
                          dot(p, float2(31.3, -18.4)) - time * 2.02,
                          dot(p, float2(44.3, 33.2)) - time * 3.24);
    float4 pulse = cos(phase);
    float2 slope = float2(dot(pulse, float4(0.020, -0.009, 0.011, 0.004)),
                          dot(pulse, float4(0.015, 0.022, -0.006, 0.004)));
    float4 curvature = sin(phase);
    float focus = dot(curvature, float4(0.40, 0.31, 0.23, 0.19));
    float caustic = smoothstep(0.37, 0.95, focus);
    return {slope, caustic};
}

float3 behindFish(float3 bed, float2 p, constant float4 *fish, float2 slope) {
    float4 pose = fish[0];
    float2 delta = p - pose.xy;
    if (dot(delta, delta) > pose.z * pose.z * 1.35) return bed;
    float depth = pose.w;
    float4 middle = fish[8];
    float2 normal = middle.zw;
    float2 rear = float2(-normal.y, normal.x);
    float2 shadowPoint = delta / pose.z - middle.xy - float2(0.18, 0.27) * (1.12 - depth) - slope * 0.40;
    float2 projected = float2(dot(shadowPoint, rear) * mix(2.25, 3.01, depth),
                              dot(shadowPoint, normal) * mix(3.3, 7.9, depth));
    float shadow = exp(-dot(projected, projected) * 1.5);
    // The soft light follows the moving back, spilling into the water beyond the body.
    float2 local = delta / pose.z;
    float2 nearHead = local - fish[5].xy + normal * 0.086;
    float2 nearTail = local - fish[11].xy - rear * 0.062;
    float2 glint = float2(dot(nearHead, rear) * 2.85, dot(nearHead, normal) * 4.4);
    float2 trail = float2(dot(nearTail, rear) * 3.8, dot(nearTail, normal) * 4.1);
    float glimmer = exp(-dot(glint, glint) * 1.28) * 0.90
                  + exp(-dot(trail, trail) * 1.65) * 0.26;
    float3 color = mix(float3(0.043, 0.116, 0.131), float3(0.050, 0.151, 0.180), depth);
    return bed * (1 - shadow * (0.10 + 0.13 * depth)) + glimmer * color;
}

float3 swim(float3 below, texture2d<float> sprite, float2 p, float2 slope, float caustic,
            float light, float leafCover, constant float4 *fish) {
    float4 pose = fish[0];
    float4 form = fish[1];
    float depth = pose.w;
    float2 q = (p + slope * mix(0.028, 0.081, depth) - pose.xy) / pose.z;
    if (dot(q, q) > 0.76 * 0.76) return below;

    // Transport the texture along arc-length samples and the local cross section of the spine.
    constant float4 *spine = fish + 2;
    float best = 3.0;
    float s = 0;
    float across = 0;
    for (int i = 0; i < spineSegments; ++i) {
        float4 a = spine[i];
        float4 b = spine[i + 1];
        float2 segment = b.xy - a.xy;
        float u = clamp(dot(q - a.xy, segment) / dot(segment, segment),
                        i == 0 ? -0.40 : 0.0,
                        i == spineSegments - 1 ? 1.40 : 1.0);
        float2 offset = q - (a.xy + segment * u);
        float distance = dot(offset, offset);
        if (distance < best) {
            best = distance;
            s = (float(i) + u) / float(spineSegments);
            across = dot(offset, normalize(mix(a.zw, b.zw, saturate(u))));
        }
    }
    float finDistance = (s - 0.29) * 6.1;
    float fin = exp(-finDistance * finDistance) * smoothstep(0.075, 0.17, abs(across));
    across *= 1 + fin * sin(form.y * 1.85 + sign(across) * 0.32) * (0.11 + 0.15 * form.z);
    float2 uv = float2(s, 0.5 + across / form.x);
    if (any(uv < 0) || any(uv > 1)) return below;

    float4 photo = sprite.sample(spriteSampler, uv, level(depth * 1.30));
    if (photo.a < 0.003) return below;
    float3 original = photo.rgb;
    float luminance = dot(original, float3(0.25, 0.62, 0.13));
    float pigment = smoothstep(0.018, 0.27, original.r - original.b);
    float saturation = mix(0.96, 1.105, pigment) - depth * 0.10;
    float3 tissue = max(float3(0), mix(float3(luminance), original, saturation));
    tissue *= 1 + pigment * 0.052;
    float3 absorption = exp(-depth * float3(0.61, 0.37, 0.20));
    float pitchLight = 1 - 0.11 * sin(form.w) * (uv.x - 0.45);
    float dorsal = exp(-across * across * 164) * smoothstep(0.01, 0.18, s)
                   * (1 - smoothstep(0.62, 0.90, s));
    float gleam = dorsal * (0.040 + 0.105 * caustic);
    float3 lit = tissue * absorption * (light + caustic * mix(0.23, 0.13, depth)) * pitchLight;
    lit += float3(0.77, 0.91, 1.0) * gleam;
    float haze = 0.027 + depth * 0.155;
    float3 waterLight = mix(float3(0.103, 0.252, 0.292), below, 0.42);
    lit = mix(lit, waterLight, haze);
    // Large-scale contrast fades gradually on a dive while the markings keep their color.
    float clear = 1 - leafCover * smoothstep(0.49, 0.69, depth);
    return mix(below, lit, photo.a * (0.99 - 0.16 * depth) * clear);
}

float2 rotatedUV(float2 delta, float2 orientation, float diameter) {
    return float2(dot(delta, orientation), dot(delta, float2(-orientation.y, orientation.x)))
           / diameter + 0.5;
}

float4 plant(texture2d<float> atlas, float2 uv, float tile, float mip) {
    if (any(uv < 0) || any(uv > 1)) return float4(0);
    return atlas.sample(detailSampler, (float2(fmod(tile, 3.0), floor(tile / 3.0)) + uv) / 3.0,
                        level(mip));
}

float4 atlasTile(texture2d<float> sprites, float2 uv, float2 tile, float2 grid, float mip) {
    if (any(uv < 0) || any(uv > 1)) return float4(0);
    return sprites.sample(detailSampler, (uv + tile) / grid, level(mip));
}

float4 bedObjects(float3 rock, float2 p, float time, texture2d<float> props, constant float4 *objects) {
    float plantCover = 0;
    for (int i = 0; i < bedDetailCount; ++i) {
        float4 object = objects[i * 2];
        float2 delta = p - object.xy;
        if (dot(delta, delta) > object.z * object.z * 0.64) continue;
        float2 axis = objects[i * 2 + 1].xy;
        float2 uv = rotatedUV(delta, axis, object.z);
        // The rooted leaves bend more at their ends than at the center of the clump.
        float distance = length(uv - 0.50);
        uv += distance * distance * float2(sin(time * 0.79 + float(i) * 3.4 - uv.y * 4),
                                           cos(time * 0.71 + float(i) - uv.x * 5)) * 0.088;
        float2 tile = float2(object.w, 0);
        float2 shadeUV = rotatedUV(delta - float2(0.006, 0.011), axis, object.z * 1.025);
        float4 contact = atlasTile(props, shadeUV, tile, float2(2, 1), 3.65);
        rock *= 1 - contact.a * 0.19;
        float4 material = atlasTile(props, uv, tile, float2(2, 1), 1.5);
        float3 light = mix(float3(0.48, 0.74, 0.82), float3(0.74, 0.94, 0.93), rock.g);
        float3 underwater = mix(material.rgb * light, rock, 0.28);
        rock = mix(rock, underwater, material.a * 0.71);
        plantCover = plantCover * (1 - material.a) + material.a * 0.90;
    }
    return float4(rock, plantCover);
}

float3 smallSwimmers(float3 color, float2 p, float2 slope, float2 bedRefraction, float light,
                     texture2d<float> fauna, constant float4 *swimmers) {
    for (int i = 0; i < swimmerCount; ++i) {
        float4 actor = swimmers[i * 2];
        float4 motion = swimmers[i * 2 + 1];
        float2 throughWater = actor.w < 0.5 ? slope * mix(0.033, 0.095, motion.w) : bedRefraction;
        float2 delta = p - actor.xy + throughWater;
        if (dot(delta, delta) > actor.z * actor.z * 0.55) continue;
        float2 uv = rotatedUV(delta, -motion.xy, actor.z);
        if (actor.w < 0.5) {
            float tail = smoothstep(0.29, 0.91, uv.x);
            uv.y += sin(motion.z - uv.x * 8.0) * tail * tail * 0.14;
        } else if (actor.w < 1.5) {
            uv.y += sin(motion.z - uv.x * 13.5) * (1 - smoothstep(0.13, 0.41, uv.x)) * 0.037;
        }
        float4 silhouette = atlasTile(fauna, uv + float2(0.01, -0.10), float2(actor.w, 0), float2(3, 1), 3.0);
        color *= 1 - silhouette.a * (actor.w < 0.5 ? 0.07 : 0.20);
        float4 animal = atlasTile(fauna, uv, float2(actor.w, 0), float2(3, 1), 0.95);
        float3 tint = mix(float3(0.83, 0.98, 1.0), float3(0.62, 0.86, 0.89), motion.w);
        float3 tissue = mix(animal.rgb * tint * (0.83 + light * 0.28),
                            float3(0.095, 0.201, 0.233), 0.16 + 0.25 * motion.w);
        if (actor.w < 0.5) tissue *= float3(0.63, 0.76, 0.80);
        color = mix(color, tissue, animal.a * (0.89 - 0.17 * motion.w));
    }
    return color;
}

float ellipseMask(float2 point, float2 radius, float edge) {
    return 1 - smoothstep(1 - edge, 1 + edge, length(point / radius));
}

float3 skimmer(float3 below, float2 p, constant float4 *insect, float time) {
    float4 entry = insect[0];
    if (entry.w < 0.002) return below;
    float2 delta = p - entry.xy;
    if (dot(delta, delta) > 0.00042) return below;
    float4 body = insect[1];
    float2 tangent = body.xy;
    float shadowRadius = mix(0.0035, 0.0088, entry.z);
    float2 shadow = (delta - float2(0.003, 0.006) * entry.z) / shadowRadius;
    below *= 1 - exp(-dot(shadow, shadow) * 1.8) * (1 - entry.z) * entry.w * 0.17;

    float length = (0.019 - body.z * 0.003) * (0.96 + 0.12 * entry.z);
    float2 q = rotatedUV(delta, tangent, length) - 0.5;
    float abdomen = ellipseMask(q - float2(-0.15, 0), float2(0.32, 0.069), 0.45);
    float thorax = ellipseMask(q - float2(0.17, 0), float2(0.137, 0.108), 0.33);
    float head = ellipseMask(q - float2(0.32, 0), float2(0.106, 0.106), 0.32);
    float spread = 0.79 + 0.16 * sin(time * 61 + body.z);
    float halfX = abs(q.y);
    float2 frontWing = float2(q.x - 0.12 + halfX * 0.12, (halfX - 0.28 * spread));
    float2 rearWing = float2(q.x + 0.095 + halfX * 0.34, (halfX - 0.25 * spread));
    float wings = max(ellipseMask(frontWing, float2(0.082, 0.28 * spread), 0.43),
                      ellipseMask(rearWing, float2(0.102, 0.25 * spread), 0.40));
    float light = 0.21 + 0.12 * sin(time * 53 + body.z * 4.3);
    below = mix(below, float3(0.52, 0.64, 0.64), wings * light * entry.w);
    float3 pigment = body.z < 0.5 ? float3(0.088, 0.24, 0.225) : float3(0.29, 0.21, 0.12);
    below = mix(below, pigment, abdomen * 0.86 * entry.w);
    return mix(below, pigment * 0.61, max(thorax, head) * 0.92 * entry.w);
}

float stemDistance(float2 p, float2 start, float2 end) {
    float2 edge = end - start;
    float fraction = saturate(dot(p - start, edge) / max(dot(edge, edge), 0.00000001));
    return length(p - start - edge * fraction);
}

// In a vertical view the leaf blades hide most of the stem. The exposed part
// is a short projection between a common waterline and the underside of each blade.
float3 projectedStem(float3 color, float2 p, float2 slope, constant float4 *plant, float wet) {
    float4 blade = plant[0];
    float4 lean = plant[1];
    float4 waterline = plant[3];
    float2 root = waterline.xy;
    float2 relative = p - root;
    if (dot(relative, relative) > 0.014 || lean.w == 0) return color;
    float2 petiole = (plant[2].xy - 0.5) * blade.z;
    float2 across = float2(-lean.y, lean.x);
    float2 tip = blade.xy + lean.xy * petiole.x + across * petiole.y;
    float2 curve = mix(root, tip, 0.44) + across * 0.004;
    float distance = min(stemDistance(p, root, curve), stemDistance(p, curve, tip));
    float edge = 1 - smoothstep(0.00057, 0.00185, distance);
    float3 stem = mix(float3(0.246, 0.166, 0.247), float3(0.154, 0.212, 0.232),
                      1 - smoothstep(0.000, 0.014, length(relative)));
    color = mix(color, stem, edge * wet * 0.91);

    if (waterline.z > 0.5) {
        float2 refracted = p + slope * 0.052;
        float2 stone = root + float2(-0.003, 0.022);
        float submerged = 1 - smoothstep(0.0005, 0.0039, stemDistance(refracted, root, stone));
        float fade = 1 - smoothstep(0.003, 0.028, length(refracted - root));
        color = mix(color, mix(color, float3(0.073, 0.144, 0.142), 0.54), submerged * fade * wet);
        // A broken surface highlight at the stalk, aligned with the current.
        float2 contact = relative * float2(0.91, 1.3);
        float radius = 0.003 + 0.0007 * sin(relative.x * 290 + slope.x * 48);
        float crescent = 1 - smoothstep(0.00035, 0.00124, abs(length(contact) - radius));
        float facing = dot(contact / max(0.002, length(contact)), float2(-0.58, -0.81));
        color += float3(0.028, 0.049, 0.057) * crescent * smoothstep(0.3, 0.92, facing) * wet;
    }
    return color;
}

fragment float4 pondFragment(VertexOut input [[stage_in]], constant float4 *data [[buffer(0)]],
    texture2d<float> bed [[texture(0)]], texture2d<float> kohaku [[texture(1)]],
    texture2d<float> ogon [[texture(2)]], texture2d<float> showa [[texture(3)]],
    texture2d<float> atlas [[texture(4)]], texture2d<float> canopy [[texture(5)]],
    texture2d<float> props [[texture(6)]], texture2d<float> fauna [[texture(7)]],
    texture2d<float> shoreline [[texture(8)]], texture2d<float> water [[texture(9)]]) {
    float time = data[0].x;
    float aspect = data[0].y;
    float2 metric = float2(aspect, 1);
    float2 p = input.uv * metric;
    float2 imageUV = coverUV(input.uv, aspect, data[0].z);
    float3 originalBed = bed.sample(detailSampler, imageUV).rgb;
    float2 userWave = clamp(waterSlope(input.uv, water), -0.077, 0.077);
    Waves wave = currents(p, time);
    float2 slope = wave.slope + userWave * 0.76;

    float2 basin = (imageUV - float2(0.53, 0.52)) * float2(2.64, 2.11);
    float depth = exp(-dot(basin, basin));
    float wet = shoreline.sample(detailSampler, imageUV).r;
    float fern = 1 - wet;
    float2 deflection = slope * mix(0.067, 0.128, depth) * wet;
    float liveBank = smoothstep(0.050, 0.24, originalBed.g - originalBed.b);
    float2 fernBreeze = float2(sin(0.97 * time + p.y * 10), sin(0.81 * time + p.x * 11)) * 0.00083;
    float2 bottomUV = coverUV((p + deflection + fernBreeze * liveBank * fern) / metric,
                              aspect, data[0].z);
    constant float4 *fish = data + 1;
    constant float4 *lilies = fish + 3 * koiStride;
    constant float4 *insects = lilies + lilyCount * lilyStride;
    constant float4 *objects = insects + insectCount;
    constant float4 *swimmers = objects + bedDetailCount * 2;
    constant float4 *dragonflies = swimmers + swimmerCount * 2;
    float3 rock = bed.sample(detailSampler, bottomUV).rgb;
    float4 planted = bedObjects(rock, p + deflection, time, props, objects);
    float3 floor = mix(planted.rgb, rock, fern);
    float caustic = wave.caustic * (1 - fern);
    float3 color = floor * (0.95 + caustic * 0.126);
    color += caustic * (1 - depth * 0.58) * float3(0.018, 0.035, 0.044);
    color = mix(color * float3(0.99, 1.001, 1.017), floor, fern);

    for (int i = 0; i < 3; ++i) color = behindFish(color, p, fish + i * koiStride, slope);
    color = smallSwimmers(color, p, slope, deflection, caustic, fauna, swimmers);
    float4 plants = float4(0);
    float surfaceShade = 1;
    for (int i = 0; i < lilyCount; ++i) {
        float4 entry = lilies[i * lilyStride];
        float2 delta = p - entry.xy;
        if (dot(delta, delta) > entry.z * entry.z * 0.68) continue;
        float4 lean = lilies[i * lilyStride + 1];
        float4 stalk = lilies[i * lilyStride + 2];
        float elevation = lean.w;
        float2 orientation = lean.xy;
        float2 side = float2(-orientation.y, orientation.x);
        float2 cast = float2(0.0085, 0.0115) + float2(0.57, 0.62) * elevation;
        float2 shadow = rotatedUV(delta - cast - deflection * 0.61,
                                  orientation, entry.z * (1.045 + elevation * 0.90));
        float shadowAlpha = plant(atlas, shadow, entry.w, 4.1 + depth * 1.25 + elevation * 13).a;
        float shade = 1 - shadowAlpha * (0.235 - 0.078 * depth + elevation * 0.40);
        color *= shade;
        surfaceShade *= shade;

        float2 uv = rotatedUV(delta, orientation, entry.z);
        float waterOverLeaf = 0;
        float2 textureSlope = float2(dot(deflection, orientation), dot(deflection, side)) / entry.z;
        if (elevation > 0) {
            float immersion = lilies[i * lilyStride + 3].w;
            float lowEdge = uv.y + 0.115 * sin(uv.x * 5.8 + stalk.z)
                + 0.053 * sin(time * 0.9 + uv.x * 9.4 + stalk.z);
            waterOverLeaf = smoothstep(0.52 - immersion * 0.26, 0.91 - immersion * 0.24, lowEdge)
                * immersion * wet;
            uv += textureSlope * waterOverLeaf * 0.84;
            float2 mirror = rotatedUV(delta + float2(-0.19, 0.74) * elevation + slope * 0.30,
                                      orientation, entry.z);
            float4 reflection = plant(atlas, mirror, entry.w, 4.2);
            color = mix(color, reflection.rgb * float3(0.51, 0.61, 0.68), reflection.a * wet * 0.062);
            float tip = min(1.0, length(uv - stalk.xy) * 1.68);
            uv.x += sin(time * 1.04 + stalk.z + uv.y * 5.1) * elevation * tip * 0.60;
            uv.y += cos(time * 0.89 + stalk.z + uv.x * 3.9) * elevation * tip * 0.34;
        } else {
            float tilt = sin(time * 0.62 + stalk.z) * 0.025 + dot(userWave, orientation) * 0.36;
            float2 center = uv - 0.5;
            uv += center * float2(tilt * 0.56, tilt);
            uv += textureSlope * (0.11 + 0.19 * length(center));
        }

        float4 leaf = plant(atlas, uv, entry.w, 0.71 + 1.24 * waterOverLeaf);
        float2 sceneUV = coverUV(entry.xy / metric, aspect, data[0].z);
        float3 reflectedLight = bed.sample(detailSampler, sceneUV, level(5.3)).rgb;
        float daylight = 0.78 + 0.34 * dot(reflectedLight, float3(0.30, 0.57, 0.13))
                       + 0.033 * sin(p.x * 5.2 + p.y * 3.0)
                       + 0.39 * dot(wave.slope, float2(-1, 1));
        float3 material = leaf.rgb * float3(1.005, 0.98, 0.97) * daylight * lean.z;
        if (elevation > 0) {
            // Borrow color from the nearby pond light. The awash edge takes on the
            // surrounding water and naturally loses contrast as the current crosses it.
            float3 ambient = mix(reflectedLight, color, 0.48);
            float gray = dot(material, float3(0.24, 0.64, 0.12));
            material = mix(material, float3(gray), 0.20);
            material = material * float3(1.02, 1.0, 0.97) + ambient * float3(0.026, 0.096, 0.124);
            float lowGleam = smoothstep(-0.01, 0.034, dot(slope, float2(-0.63, 0.78)));
            float2 leafReflectionUV = 0.50 + (imageUV - 0.50) * 0.87 + slope * 0.55;
            float3 leafReflection = canopy.sample(detailSampler, leafReflectionUV).rgb;
            float3 waterLayer = color * (0.96 + 0.093 * lowGleam)
                + leafReflection * float3(0.026, 0.047, 0.058);
            material = mix(material, waterLayer, waterOverLeaf * 0.74);
            leaf.a *= 1 - waterOverLeaf * 0.21;
        }
        plants = float4(mix(plants.rgb, material, leaf.a), plants.a * (1 - leaf.a) + leaf.a);
    }

    float lighting = 0.83 + dot(floor, float3(0.079, 0.148, 0.050))
        + 0.055 * sin(p.x * 4.0 + p.y * 3.3);
    lighting *= sqrt(surfaceShade);
    float3 koi = color;
    uint order = uint(data[0].w);
    for (uint i = 0; i < 3; ++i) {
        uint index = (order >> (2u * i)) & 3u;
        constant float4 *pose = fish + index * koiStride;
        if (index == 0) koi = swim(koi, kohaku, p, slope, caustic, lighting, planted.a, pose);
        else if (index == 1) koi = swim(koi, ogon, p, slope, caustic, lighting, planted.a, pose);
        else koi = swim(koi, showa, p, slope, caustic, lighting, planted.a, pose);
    }
    color = mix(koi, color, fern * 0.95);

    // The surface reflection goes over both the bed and the submerged fish.
    float lightNormal = dot(slope, float2(-0.68, 0.74));
    float gleam = smoothstep(0.008, 0.047, lightNormal) * (1 - fern);
    float2 reflectionUV = 0.50 + (imageUV - 0.50) * 0.87
        + slope * (0.53 + 0.20 * depth);
    float3 sky = canopy.sample(detailSampler, reflectionUV).rgb;
    float3 reflection = sky * float3(0.72, 0.88, 1.0) + float3(0.017, 0.028, 0.039);
    float2 patchPosition = (imageUV - float2(0.36, 0.30)) * float2(2.5, 1.8);
    float patch = exp(-dot(patchPosition, patchPosition) * 1.45);
    float reflected = (0.025 + 0.073 * patch + 0.10 * gleam) * (1 - fern * 0.83);
    color = mix(color, reflection, reflected);
    for (int i = 0; i < lilyCount; ++i) {
        constant float4 *plant = lilies + i * lilyStride;
        if (plant[1].w > 0) color = projectedStem(color, p, slope, plant, wet);
    }
    float bankOverlap = wet;
    color = color * (1 - plants.a * bankOverlap) + plants.rgb * bankOverlap;

    for (int i = 0; i < dragonflyCount; ++i) color = skimmer(color, p, dragonflies + i * 2, time);
    for (int i = 0; i < insectCount; ++i) {
        float2 delta = p - insects[i].xy;
        float d = dot(delta, delta);
        if (d < 0.000008) color += exp(-d * 1370000) * insects[i].z * float3(0.78, 0.86, 0.65);
    }
    return float4(saturate(color), 1);
}
