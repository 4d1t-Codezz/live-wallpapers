// The buffer holds how far the cursor has dragged the cloth at each point. It spreads and relaxes.
fragment float4 sceneBuffer(SceneVertex in [[stage_in]], constant Scene &scene [[buffer(0)]],
                            texture2d<float> last [[texture(7)]]) {
    float2 texel = 1 / scene.resolution;
    float2 drag = last.sample(imageSampler, in.uv).xy;
    float2 around = (last.sample(imageSampler, in.uv + float2(texel.x, 0)).xy
                   + last.sample(imageSampler, in.uv - float2(texel.x, 0)).xy
                   + last.sample(imageSampler, in.uv + float2(0, texel.y)).xy
                   + last.sample(imageSampler, in.uv - float2(0, texel.y)).xy) * 0.25;
    drag = mix(drag, around, 0.42);
    float2 offset = in.uv * float2(scene.aspect, 1) - scene.cursor;
    float touch = exp(-dot(offset, offset) * 62);
    drag += scene.velocity * touch * scene.delta * 0.60;
    float size = length(drag);
    drag *= min(1.0, 0.13 / max(size, 1e-5));
    return float4(drag * exp(-scene.delta * 0.62), 0, 1);
}

// Height of the cloth. Each wave bends the coordinates of the next, which makes long soft folds.
float cloth(float2 p, float time) {
    p = rotate(p, -0.42) * float2(1.0, 1.75);
    float t = time * 0.055;
    p += 0.34 * float2(sin(p.y * 1.7 + t * 1.3), cos(p.x * 1.4 - t));
    p += 0.23 * float2(sin(p.y * 2.9 - t * 1.7 + 1.3), cos(p.x * 2.3 + t * 1.1 + 0.6));
    p += 0.12 * float2(sin(p.y * 5.1 + t * 2.1 + 2.9), cos(p.x * 4.3 - t * 1.6 + 4.1));
    float folds = sin(p.x * 2.1 + p.y * 3.3 + t * 1.4);
    float ripple = sin(p.x * 4.4 - p.y * 5.6 - t * 2.2 + folds * 1.5);
    return folds * 0.62 + ripple * 0.19 + 0.05 * sin(p.y * 13 + p.x * 3 + ripple * 2);
}

fragment float4 sceneImage(SceneVertex in [[stage_in]], constant Scene &scene [[buffer(0)]],
                           texture2d<float> buffer [[texture(7)]]) {
    float2 p = in.uv * float2(scene.aspect, 1);
    float2 drag = buffer.sample(imageSampler, in.uv).xy;
    float2 q = p - drag;
    float e = 0.0022;
    float height = cloth(q, scene.time);
    float2 slope = float2(cloth(q + float2(e, 0), scene.time) - height,
                          cloth(q + float2(0, e), scene.time) - height) / e;
    float3 normal = normalize(float3(-slope * 0.34, 1));

    float3 light = normalize(float3(-0.50, -0.62, 0.61));
    float3 halfway = normalize(light + float3(0, 0, 1));
    float diffuse = saturate(dot(normal, light) * 0.72 + 0.28);
    // Satin stretches its highlight across the threads, so the two directions get different widths.
    float2 weave = normalize(float2(0.88, 0.47));
    float2 tilt = normal.xy - halfway.xy;
    float along = dot(tilt, weave), across = dot(tilt, float2(-weave.y, weave.x));
    float sheen = exp(-(along * along * 7.5 + across * across * 21));
    float rim = pow(1 - normal.z, 1.6);

    float3 ink = float3(0.007, 0.020, 0.036), teal = float3(0.022, 0.175, 0.210);
    float3 copper = float3(0.66, 0.245, 0.135), cream = float3(1.0, 0.77, 0.57);
    float region = smoothstep(0.30, 0.78, fbm2(q * 0.95 + float2(scene.time * 0.008, 3.7), 3)
                              + 0.16 * height + 0.10 * (in.uv.x - 0.5));
    float3 base = mix(teal, copper * 0.62, region);
    float3 color = mix(ink, base, diffuse * 1.35);
    color += sheen * mix(float3(0.13, 0.42, 0.45), cream * 0.72, region) * 0.68;
    color += rim * mix(float3(0.02, 0.10, 0.13), copper * 0.34, region);
    color *= 0.80 + 0.20 * smoothstep(-0.8, 0.5, height);
    return finish(filmic(color * 1.05), in.position.xy, scene);
}
