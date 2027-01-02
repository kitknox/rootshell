//
//  CursorTrails.metal
//  rootshell
//
//  Ports of Resources/shaders/cursor_*.glsl for the gallery and split-pane
//  focus transitions. Ghostty runs the GLSL
//  in the terminal itself; keep each port in step with its source file.
//

#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// Ghostty's shadertoy uniforms, in pixels with y up. Cursor rects are
// (left, top, width, height), spanning y - height ... y.
struct CursorTrailContext {
    float2 res;
    float time;
    float change;
    float4 cur;
    float4 prev;
    float4 cursorColor;
    float4 colorA;
    float4 colorB;
    // iCursorRadius: the current cursor's corner radius, in pixels.
    float radius;
    // The pane overlay accumulates RGB coverage in alpha, starting at zero.
    bool overlay;
};

typedef thread const CursorTrailContext &Ctx;

// MARK: - Shared helpers

// GLSL's formula, which several shaders call with reversed edges.
static float sstep(float e0, float e1, float x) {
    float t = clamp((x - e0) / (e1 - e0), 0.0, 1.0);
    return t * t * (3.0 - 2.0 * t);
}

static float2 ndc(float2 value, float isPosition, float2 res) {
    return (value * 2.0 - res * isPosition) / res.y;
}

static float4 ndcRect(float4 r, float2 res) {
    return float4(ndc(r.xy, 1.0, res), ndc(r.zw, 0.0, res));
}

static float sdRect(float2 p, float2 center, float2 halfSize) {
    float2 d = abs(p - center) - halfSize;
    return length(max(d, float2(0.0))) + min(max(d.x, d.y), 0.0);
}

// The cursor's own rect, with its corners rounded as they are drawn.
static float sdCursor(float2 p, float2 center, float2 halfSize, Ctx c) {
    float r = min(c.radius * 2.0 / c.res.y, min(halfSize.x, halfSize.y));
    return sdRect(p, center, halfSize - r) - r;
}

static bool outsideQuad(float2 pixel, float2 res, float2 a, float2 b, float2 c, float2 d, float margin) {
    float2 lo = min(min(a, b), min(c, d));
    float2 hi = max(max(a, b), max(c, d));
    // Test in pixel space to avoid changing rounding at the cursor edge.
    float2 p = pixel * 2.0 - res;
    return any(p < (lo - margin) * res.y) || any(p > (hi + margin) * res.y);
}

static float seg(float2 p, float2 a, float2 b, thread float &s, float d) {
    float2 e = b - a;
    float2 w = p - a;
    float2 proj = a + e * clamp(dot(w, e) / dot(e, e), 0.0, 1.0);
    float segd = dot(p - proj, p - proj);
    d = min(d, segd);

    float c0 = step(0.0, p.y - a.y);
    float c1 = 1.0 - step(0.0, p.y - b.y);
    float c2 = 1.0 - step(0.0, e.x * w.y - e.y * w.x);
    float allCond = c0 * c1 * c2;
    float noneCond = (1.0 - c0) * (1.0 - c1) * (1.0 - c2);
    float flip = mix(1.0, -1.0, step(0.5, allCond + noneCond));
    s *= flip;
    return d;
}

static float sdConvexQuad(float2 p, float2 v1, float2 v2, float2 v3, float2 v4) {
    float s = 1.0;
    float d = dot(p - v1, p - v1);
    d = seg(p, v1, v2, s, d);
    d = seg(p, v2, v3, s, d);
    d = seg(p, v3, v4, s, d);
    d = seg(p, v4, v1, s, d);
    return s * sqrt(d);
}

static float sdParallelogram(float2 p, float2 v0, float2 v1, float2 v2, float2 v3) {
    float s = 1.0;
    float d = dot(p - v0, p - v0);
    d = seg(p, v0, v3, s, d);
    d = seg(p, v1, v0, s, d);
    d = seg(p, v2, v1, s, d);
    d = seg(p, v3, v2, s, d);
    return s * sqrt(d);
}

static float topVertexFlag(float2 a, float2 b) {
    float condition1 = step(b.x, a.x) * step(a.y, b.y);
    float condition2 = step(a.x, b.x) * step(b.y, a.y);
    return 1.0 - max(condition1, condition2);
}

static float2 rectCenter(float4 r) {
    return float2(r.x + r.z / 2.0, r.y - r.w / 2.0);
}

static float easeOutCirc(float x) {
    float y = x - 1.0;
    return sqrt(max(1.0 - y * y, 0.0));
}

static float easeOutCubic(float x) {
    float y = 1.0 - x;
    return 1.0 - y * y * y;
}

static float blendCurve(float t) {
    float sqr = t * t;
    return sqr / (2.0 * (sqr - t) + 1.0);
}

static float hash(float2 st) {
    return fract(sin(dot(st, float2(12.9898, 78.233))) * 43758.5453123);
}

static float valueNoise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    float a = hash(i);
    float b = hash(i + float2(1.0, 0.0));
    float c = hash(i + float2(0.0, 1.0));
    float d = hash(i + float2(1.0, 1.0));
    float2 u = f * f * (3.0 - 2.0 * f);
    return mix(a, b, u.x) + (c - a) * u.y * (1.0 - u.x) + (d - b) * u.x * u.y;
}

static float durationFromDot(float dotValue, float lead, float side, float trail) {
    float isLead = step(0.5, dotValue);
    float isSide = step(-0.5, dotValue) * (1.0 - isLead);
    float duration = mix(trail, side, isSide);
    return mix(duration, lead, isLead);
}

// MARK: - Warp (cursor_warp.glsl)

static float4 warp(float2 fragCoord, float4 fragColor, Ctx c) {
    const float DURATION = 0.2;
    const float TRAIL_SIZE = 0.8;
    const float THRESHOLD_MIN_DISTANCE = 1.5;
    const float BLUR = 1.0;
    const float TRAIL_THICKNESS = 1.0;
    const float TRAIL_THICKNESS_X = 0.9;

    float2 vu = ndc(fragCoord, 1.0, c.res);
    float2 offsetFactor = float2(-0.5, 0.5);
    float4 currentCursor = ndcRect(c.cur, c.res);
    float4 previousCursor = ndcRect(c.prev, c.res);

    float2 centerCC = currentCursor.xy - (currentCursor.zw * offsetFactor);
    float2 halfSizeCC = currentCursor.zw * 0.5;
    float2 centerCP = previousCursor.xy - (previousCursor.zw * offsetFactor);

    float sdfCurrentCursor = sdCursor(vu, centerCC, halfSizeCC, c);
    float lineLength = distance(centerCC, centerCP);
    float minDist = currentCursor.w * THRESHOLD_MIN_DISTANCE;
    float4 newColor = fragColor;
    float baseProgress = c.time - c.change;

    if (lineLength > minDist && baseProgress < DURATION - 0.001) {
        float ccHalfHeight = currentCursor.w * 0.5;
        float ccCenterY = currentCursor.y - ccHalfHeight;
        float ccNewHalfHeight = ccHalfHeight * TRAIL_THICKNESS;
        float ccHalfWidth = currentCursor.z * 0.5;
        float ccCenterX = currentCursor.x + ccHalfWidth;
        float ccNewHalfWidth = ccHalfWidth * TRAIL_THICKNESS_X;
        float2 ccTL = float2(ccCenterX - ccNewHalfWidth, ccCenterY + ccNewHalfHeight);
        float2 ccTR = float2(ccCenterX + ccNewHalfWidth, ccCenterY + ccNewHalfHeight);
        float2 ccBL = float2(ccCenterX - ccNewHalfWidth, ccCenterY - ccNewHalfHeight);
        float2 ccBR = float2(ccCenterX + ccNewHalfWidth, ccCenterY - ccNewHalfHeight);

        float cpHalfHeight = previousCursor.w * 0.5;
        float cpCenterY = previousCursor.y - cpHalfHeight;
        float cpNewHalfHeight = cpHalfHeight * TRAIL_THICKNESS;
        float cpHalfWidth = previousCursor.z * 0.5;
        float cpCenterX = previousCursor.x + cpHalfWidth;
        float cpNewHalfWidth = cpHalfWidth * TRAIL_THICKNESS_X;
        float2 cpTL = float2(cpCenterX - cpNewHalfWidth, cpCenterY + cpNewHalfHeight);
        float2 cpTR = float2(cpCenterX + cpNewHalfWidth, cpCenterY + cpNewHalfHeight);
        float2 cpBL = float2(cpCenterX - cpNewHalfWidth, cpCenterY - cpNewHalfHeight);
        float2 cpBR = float2(cpCenterX + cpNewHalfWidth, cpCenterY - cpNewHalfHeight);

        const float DURATION_TRAIL = DURATION;
        const float DURATION_LEAD = DURATION * (1.0 - TRAIL_SIZE);
        const float DURATION_SIDE = (DURATION_LEAD + DURATION_TRAIL) / 2.0;

        float2 moveVec = centerCC - centerCP;
        float2 s = sign(moveVec);

        float dotTL = dot(float2(-1.0, 1.0), s);
        float dotTR = dot(float2(1.0, 1.0), s);
        float dotBL = dot(float2(-1.0, -1.0), s);
        float dotBR = dot(float2(1.0, -1.0), s);

        float durTL = durationFromDot(dotTL, DURATION_LEAD, DURATION_SIDE, DURATION_TRAIL);
        float durTR = durationFromDot(dotTR, DURATION_LEAD, DURATION_SIDE, DURATION_TRAIL);
        float durBL = durationFromDot(dotBL, DURATION_LEAD, DURATION_SIDE, DURATION_TRAIL);
        float durBR = durationFromDot(dotBR, DURATION_LEAD, DURATION_SIDE, DURATION_TRAIL);

        float isMovingRight = step(0.5, s.x);
        float isMovingLeft = step(0.5, -s.x);
        float durRightRail = durationFromDot((dotTR + dotBR) * 0.5, DURATION_LEAD, DURATION_SIDE, DURATION_TRAIL);
        float durLeftRail = durationFromDot((dotTL + dotBL) * 0.5, DURATION_LEAD, DURATION_SIDE, DURATION_TRAIL);

        float finalTL = mix(durTL, durLeftRail, isMovingLeft);
        float finalBL = mix(durBL, durLeftRail, isMovingLeft);
        float finalTR = mix(durTR, durRightRail, isMovingRight);
        float finalBR = mix(durBR, durRightRail, isMovingRight);

        float progTL = easeOutCirc(clamp(baseProgress / finalTL, 0.0, 1.0));
        float progTR = easeOutCirc(clamp(baseProgress / finalTR, 0.0, 1.0));
        float progBL = easeOutCirc(clamp(baseProgress / finalBL, 0.0, 1.0));
        float progBR = easeOutCirc(clamp(baseProgress / finalBR, 0.0, 1.0));

        float2 vTL = mix(cpTL, ccTL, progTL);
        float2 vTR = mix(cpTR, ccTR, progTR);
        float2 vBR = mix(cpBR, ccBR, progBR);
        float2 vBL = mix(cpBL, ccBL, progBL);

        if (outsideQuad(fragCoord, c.res, vTL, vTR, vBR, vBL, BLUR * 2.0 / c.res.y)) return fragColor;
        float sdfTrail = sdConvexQuad(vu, vTL, vTR, vBR, vBL);
        // The source's diagonal-only blur shadows itself, so BLUR always applies.
        float shapeAlpha = 1.0 - sstep(0.0, ndc(float2(BLUR), 0.0, c.res).x, sdfTrail);
        float finalAlpha = c.cursorColor.a * shapeAlpha;

        newColor = mix(newColor, float4(c.cursorColor.rgb, c.overlay ? 1.0 : newColor.a), finalAlpha);
        newColor = mix(newColor, fragColor, step(sdfCurrentCursor, 0.0));
    }
    return newColor;
}

// MARK: - Sweep (cursor_sweep.glsl), Neon (cursor_neon.glsl), Aurora (cursor_aurora_template.glsl)

// The shrinking sweep these three share: parallelogram for diagonal moves,
// box for straight ones.
static float sweepTrail(float2 fragCoord, Ctx c, float2 vu, float4 currentCursor, float4 previousCursor,
                        float2 centerCC, float2 centerCP, float shrinkFactor, float trailLength, float margin) {
    float2 delta = abs(centerCC - centerCP);
    float threshold = 0.001;
    float isStraightMove = max(step(delta.y, threshold), step(delta.x, threshold));

    if (isStraightMove > 0.5) {
        float2 minCenter = min(centerCP, centerCC);
        float2 maxCenter = max(centerCP, centerCC);
        float2 boxSizeFull = (maxCenter - minCenter) + currentCursor.zw;
        float2 boxCenterFull = (minCenter + maxCenter) * 0.5;
        float2 boxSizeStart = mix(currentCursor.zw, boxSizeFull, trailLength);
        float2 boxCenterStart = mix(centerCC, boxCenterFull, trailLength);
        float2 animSize = mix(boxSizeStart, currentCursor.zw, shrinkFactor);
        float2 animCenter = mix(boxCenterStart, centerCC, shrinkFactor);
        return sdRect(vu, animCenter, animSize * 0.5);
    }

    float topFlag = topVertexFlag(currentCursor.xy, previousCursor.xy);
    float bottomFlag = 1.0 - topFlag;
    float2 v0 = float2(currentCursor.x + currentCursor.z * topFlag, currentCursor.y - currentCursor.w);
    float2 v1 = float2(currentCursor.x + currentCursor.z * bottomFlag, currentCursor.y);
    float2 v2Full = float2(previousCursor.x + currentCursor.z * bottomFlag, previousCursor.y);
    float2 v3Full = float2(previousCursor.x + currentCursor.z * topFlag, previousCursor.y - previousCursor.w);
    float2 v2Anim = mix(mix(v1, v2Full, trailLength), v1, shrinkFactor);
    float2 v3Anim = mix(mix(v0, v3Full, trailLength), v0, shrinkFactor);
    if (outsideQuad(fragCoord, c.res, v0, v1, v2Anim, v3Anim, margin)) return margin;
    return sdParallelogram(vu, v0, v1, v2Anim, v3Anim);
}

static float4 sweep(float2 fragCoord, float4 fragColor, Ctx c) {
    const float DURATION = 0.2;
    const float TRAIL_LENGTH = 0.5;
    const float BLUR = 2.0;
    if (c.time - c.change >= DURATION) return fragColor;

    float2 vu = ndc(fragCoord, 1.0, c.res);
    float2 offsetFactor = float2(-0.5, 0.5);
    float4 currentCursor = ndcRect(c.cur, c.res);
    float4 previousCursor = ndcRect(c.prev, c.res);
    float2 centerCC = currentCursor.xy - (currentCursor.zw * offsetFactor);
    float2 centerCP = previousCursor.xy - (previousCursor.zw * offsetFactor);
    float sdfCurrentCursor = sdCursor(vu, centerCC, currentCursor.zw * 0.5, c);
    float lineLength = distance(centerCC, centerCP);
    float4 newColor = fragColor;
    float minDist = currentCursor.w * 1.5;
    float progress = clamp((c.time - c.change) / DURATION, 0.0, 1.0);

    if (lineLength > minDist) {
        float margin = BLUR * 2.0 / c.res.y;
        float sdfTrail = sweepTrail(fragCoord, c, vu, currentCursor, previousCursor, centerCC, centerCP,
                                    easeOutCubic(progress), TRAIL_LENGTH, margin);
        if (sdfTrail >= margin) return fragColor;
        float trailAlpha = 1.0 - sstep(0.0, ndc(float2(BLUR), 0.0, c.res).x, sdfTrail);
        newColor = mix(newColor, c.overlay ? float4(c.cursorColor.rgb, 1.0) : c.cursorColor, trailAlpha);
        newColor = mix(newColor, fragColor, step(sdfCurrentCursor, 0.0));
    }
    return newColor;
}

static float4 neonGlow(float2 fragCoord, float4 fragColor, Ctx c, bool aurora) {
    const float DURATION = 0.35;
    const float TRAIL_LENGTH = 0.5;
    const float BLUR = 2.0;
    if (c.time - c.change >= DURATION) return fragColor;

    float glowRadius1 = aurora ? 0.012 : 0.015;
    float glowRadius2 = aurora ? 0.03 : 0.035;
    float glowRadius3 = aurora ? 0.055 : 0.06;
    float glowIntensity1 = aurora ? 0.85 : 0.9;
    float glowIntensity2 = aurora ? 0.45 : 0.5;
    float glowIntensity3 = aurora ? 0.2 : 0.25;

    float2 vu = ndc(fragCoord, 1.0, c.res);
    float2 offsetFactor = float2(-0.5, 0.5);
    float4 currentCursor = ndcRect(c.cur, c.res);
    float4 previousCursor = ndcRect(c.prev, c.res);
    float2 centerCC = currentCursor.xy - (currentCursor.zw * offsetFactor);
    float2 centerCP = previousCursor.xy - (previousCursor.zw * offsetFactor);
    float sdfCurrentCursor = sdCursor(vu, centerCC, currentCursor.zw * 0.5, c);
    float lineLength = distance(centerCC, centerCP);
    float minDist = currentCursor.w * 1.5;
    float progress = clamp((c.time - c.change) / DURATION, 0.0, 1.0);
    float4 newColor = fragColor;

    if (lineLength > minDist) {
        float shrinkFactor = easeOutCirc(progress);
        float glowScale = 1.0 - shrinkFactor * 0.7;
        float margin = max(BLUR * 2.0 / c.res.y, glowRadius3 * glowScale);
        float sdfTrail = sweepTrail(fragCoord, c, vu, currentCursor, previousCursor, centerCC, centerCP,
                                    shrinkFactor, TRAIL_LENGTH, margin);
        if (sdfTrail >= margin) return fragColor;
        float d = max(sdfTrail, 0.0);

        float4 trailColor;
        if (aurora) {
            float2 trailDir = centerCP - centerCC;
            float spatialT = clamp(dot(vu - centerCC, trailDir) / (dot(trailDir, trailDir) + 1e-6), 0.0, 1.0);
            float temporalT = 0.5 + 0.5 * sin(c.time * 4.0);
            float colorMix = mix(temporalT * 0.3, 0.5 + temporalT * 0.5, spatialT);
            trailColor = mix(c.colorA, c.colorB, colorMix);
        } else {
            trailColor = mix(float4(0.0, 1.0, 1.0, 1.0), float4(1.0, 0.0, 1.0, 1.0), 0.5 + 0.5 * sin(c.time * 6.0));
        }

        float fadeOut = 1.0 - progress;

        float coreAlpha = 1.0 - sstep(0.0, ndc(float2(BLUR), 0.0, c.res).x, sdfTrail);
        newColor = mix(newColor, trailColor, coreAlpha * fadeOut);

        float glow1 = sstep(glowRadius1 * glowScale, 0.0, d) * glowIntensity1 * fadeOut;
        newColor = mix(newColor, trailColor, glow1);

        float glow2 = sstep(glowRadius2 * glowScale, 0.0, d) * glowIntensity2 * fadeOut;
        if (aurora && d > glowRadius1 * glowScale && d < glowRadius3 * glowScale) {
            float2 shimmerCoord = (fragCoord * 2.0 - c.res) * (40.0 / c.res.y);
            float shimmerNoise = valueNoise(shimmerCoord + float2(c.time * 12.0, c.time * 12.0 * 0.7));
            float edgeMask = sstep(glowRadius1 * glowScale, glowRadius2 * glowScale, d)
                           * (1.0 - sstep(glowRadius2 * glowScale, glowRadius3 * glowScale, d));
            glow2 += shimmerNoise * edgeMask * 0.15 * fadeOut;
        }
        newColor = mix(newColor, trailColor, glow2);

        float glow3 = sstep(glowRadius3 * glowScale, 0.0, d) * glowIntensity3 * fadeOut;
        newColor = mix(newColor, trailColor, glow3);

        newColor = mix(newColor, fragColor, step(sdfCurrentCursor, 0.0));
    }
    return newColor;
}

// MARK: - Tail (cursor_tail.glsl)

static float4 tail(float2 fragCoord, float4 fragColor, Ctx c) {
    const float DURATION = 0.09;
    const float MAX_TRAIL_LENGTH = 0.2;
    const float THRESHOLD_MIN_DISTANCE = 1.5;
    const float BLUR = 2.0;
    if (c.time - c.change >= DURATION) return fragColor;

    float2 vu = ndc(fragCoord, 1.0, c.res);
    float2 offsetFactor = float2(-0.5, 0.5);
    float4 currentCursor = ndcRect(c.cur, c.res);
    float4 previousCursor = ndcRect(c.prev, c.res);
    float2 centerCC = currentCursor.xy - (currentCursor.zw * offsetFactor);
    float2 centerCP = previousCursor.xy - (previousCursor.zw * offsetFactor);
    float lineLength = length(centerCP - centerCC);
    float sdfCurrentCursor = sdCursor(vu, centerCC, currentCursor.zw * 0.5, c);
    float4 newColor = fragColor;
    float minDist = currentCursor.w * THRESHOLD_MIN_DISTANCE;
    float progress = clamp((c.time - c.change) / DURATION, 0.0, 1.0);

    if (lineLength > minDist) {
        float tailDelayFactor = MAX_TRAIL_LENGTH / lineLength;
        float isLongMove = step(MAX_TRAIL_LENGTH, lineLength);
        float headEasedShort = easeOutCirc(progress);
        float tailEasedShort = easeOutCirc(sstep(tailDelayFactor, 1.0, progress));
        float headEased = mix(1.0, headEasedShort, isLongMove);
        float tailEased = mix(easeOutCirc(progress), tailEasedShort, isLongMove);

        float2 deltaAbs = abs(centerCC - centerCP);
        float threshold = 0.001;
        float isStraightMove = max(step(deltaAbs.y, threshold), step(deltaAbs.x, threshold));

        float margin = BLUR * 2.0 / c.res.y;
        float sdfTrail;
        if (isStraightMove > 0.5) {
            float2 headCenter = mix(centerCP, centerCC, headEased);
            float2 tailCenter = mix(centerCP, centerCC, tailEased);
            float2 minCenter = min(headCenter, tailCenter);
            float2 maxCenter = max(headCenter, tailCenter);
            float2 boxSize = (maxCenter - minCenter) + currentCursor.zw;
            float2 boxCenter = (minCenter + maxCenter) * 0.5;
            sdfTrail = sdRect(vu, boxCenter, boxSize * 0.5);
        } else {
            float2 headTL = mix(previousCursor.xy, currentCursor.xy, headEased);
            float2 tailTL = mix(previousCursor.xy, currentCursor.xy, tailEased);
            float isTopRightLeading = topVertexFlag(currentCursor.xy, previousCursor.xy);
            float isBottomLeftLeading = 1.0 - isTopRightLeading;
            float2 v0 = float2(headTL.x + currentCursor.z * isTopRightLeading, headTL.y - currentCursor.w);
            float2 v1 = float2(headTL.x + currentCursor.z * isBottomLeftLeading, headTL.y);
            float2 v2 = float2(tailTL.x + currentCursor.z * isBottomLeftLeading, tailTL.y);
            float2 v3 = float2(tailTL.x + currentCursor.z * isTopRightLeading, tailTL.y - previousCursor.w);
            if (outsideQuad(fragCoord, c.res, v0, v1, v2, v3, margin)) return fragColor;
            sdfTrail = sdParallelogram(vu, v0, v1, v2, v3);
        }
        if (sdfTrail >= margin) return fragColor;
        float trailAlpha = 1.0 - sstep(0.0, ndc(float2(BLUR), 0.0, c.res).x, sdfTrail);
        newColor = mix(newColor, c.overlay ? float4(c.cursorColor.rgb, 1.0) : c.cursorColor, trailAlpha);
        newColor = mix(newColor, fragColor, step(sdfCurrentCursor, 0.0));
    }
    return newColor;
}

// MARK: - Blaze (cursor_blaze.glsl)

static float4 blaze(float2 fragCoord, float4 fragColor, Ctx c) {
    const float4 TRAIL_COLOR = float4(1.0, 0.725, 0.161, 1.0);
    const float4 TRAIL_COLOR_ACCENT = float4(1.0, 0.0, 0.0, 1.0);
    const float DURATION = 0.5;
    const float DRAW_THRESHOLD = 1.5;
    if (c.time - c.change >= DURATION) return fragColor;

    float2 vu = ndc(fragCoord, 1.0, c.res);
    float2 offsetFactor = float2(-0.5, 0.5);
    float4 currentCursor = ndcRect(c.cur, c.res);
    float4 previousCursor = ndcRect(c.prev, c.res);

    float vertexFactor = topVertexFlag(currentCursor.xy, previousCursor.xy);
    float invertedVertexFactor = 1.0 - vertexFactor;
    float2 v0 = float2(currentCursor.x + currentCursor.z * vertexFactor, currentCursor.y - currentCursor.w);
    float2 v1 = float2(currentCursor.x + currentCursor.z * invertedVertexFactor, currentCursor.y);
    float2 v2 = float2(previousCursor.x + currentCursor.z * invertedVertexFactor, previousCursor.y);
    float2 v3 = float2(previousCursor.x + currentCursor.z * vertexFactor, previousCursor.y - previousCursor.w);

    float4 newColor = fragColor;
    float progress = blendCurve(clamp((c.time - c.change) / DURATION, 0.0, 1.0));
    float y = 1.0 - progress;
    float y2 = y * y;
    float y4 = y2 * y2;
    float easedProgress = y4 * y4 * y2;

    float2 centerCC = rectCenter(currentCursor);
    float2 centerCP = rectCenter(previousCursor);
    float cursorSize = max(currentCursor.z, currentCursor.w);
    float lineLength = distance(centerCC, centerCP);

    if (lineLength > DRAW_THRESHOLD * cursorSize) {
        float distanceToEnd = distance(vu, centerCC);
        float reach = lineLength * easedProgress;
        if (distanceToEnd >= reach) return fragColor;
        float alphaModifier = distanceToEnd / reach;

        float sdfCursor = sdCursor(vu, currentCursor.xy - (currentCursor.zw * offsetFactor), currentCursor.zw * 0.5, c);
        float sdfTrail = sdParallelogram(vu, v0, v1, v2, v3);

        newColor = mix(newColor, TRAIL_COLOR_ACCENT, 1.0 - sstep(sdfTrail, -0.01, 0.001));
        newColor = mix(newColor, TRAIL_COLOR, 1.0 - sstep(0.0, ndc(float2(2.0), 0.0, c.res).x, sdfTrail));
        newColor = mix(fragColor, newColor, 1.0 - alphaModifier);
        return mix(newColor, fragColor, step(sdfCursor, 0.0));
    }
    return fragColor;
}

// MARK: - Tesla Coil (cursor_tesla_coil.glsl)

static float fbm(float2 p) {
    float value = 0.0;
    float amplitude = 0.5;
    for (int i = 0; i < 4; i++) {
        value += amplitude * valueNoise(p);
        p *= 2.0;
        amplitude *= 0.5;
    }
    return value;
}

static float electricArc(float2 p, float2 a, float2 dir, float dist, float time, float progress) {
    float2 perp = float2(-dir.y, dir.x);
    float t = clamp(dot(p - a, dir) / dist, 0.0, 1.0);
    float2 projected = a + dir * t * dist;
    float2 offset = perp * (fbm(float2(t * 8.0, time * 3.0)) - 0.5) * 0.08 * progress;
    float d = length(p - (projected + offset));
    if (progress > 0.5) {
        float2 branchOffset = perp * (sin(t * 3.0 + time * 8.0) * 0.02 * progress);
        d = min(d, length(p - (projected + branchOffset)));
    }
    return d;
}

static float4 teslaCoil(float2 fragCoord, float4 fragColor, Ctx c) {
    const float DURATION = 0.8;
    const float CURSOR_OPACITY = 0.5;
    const float4 TRAIL_COLOR = float4(1.0, 0.2, 0.2, 1.0);
    const float4 TRAIL_COLOR_ACCENT = float4(1.0, 0.5, 0.5, 1.0);
    const float4 ELECTRIC_COLOR = float4(1.0, 0.3, 0.3, 1.0);
    const float GLOW_INTENSITY = 0.3;
    const float TAIL_EXTENSION = 1.5;
    if (min(c.cur.z, c.cur.w) <= 0.0) return fragColor;

    float2 vu = ndc(fragCoord, 1.0, c.res);
    float4 currentCursor = ndcRect(c.cur, c.res);
    float4 previousCursor = ndcRect(c.prev, c.res);
    float2 centerCC = rectCenter(currentCursor);
    float2 centerCP = rectCenter(previousCursor);
    float2 centerCPNew = centerCP + (centerCP - centerCC) * TAIL_EXTENSION;

    float progress = blendCurve(clamp((c.time - c.change) / DURATION, 0.0, 1.0));
    float y = 1.0 - progress;
    float easedProgress = y * y * y;

    float lineLength = distance(centerCC, centerCPNew);
    float sdfCursor = sdCursor(vu, centerCC, currentCursor.zw * 0.5, c);
    float cursorAlpha = 1.0 - sstep(0.0, 0.01, sdfCursor);

    if (easedProgress <= 0.0 || lineLength == 0.0) {
        return mix(fragColor, TRAIL_COLOR, cursorAlpha * CURSOR_OPACITY);
    }

    float distanceToEnd = distance(vu, centerCC);
    float2 dir = normalize(centerCPNew - centerCC);
    float lateral = abs(dot(vu - centerCC, float2(-dir.y, dir.x)));
    // Maximum noise displacement plus peak arc thickness.
    if (distanceToEnd >= lineLength * easedProgress || lateral > 0.04 * easedProgress + 0.008) {
        return mix(fragColor, TRAIL_COLOR, cursorAlpha * CURSOR_OPACITY);
    }
    float alphaModifier = distanceToEnd / (lineLength * easedProgress);
    float trailOpacity = 1.0 - sstep(0.0, 1.0, alphaModifier);

    float arcThickness = 0.005 + 0.003 * sin(c.time * 30.0);
    float arc = electricArc(vu, centerCC, dir, lineLength, c.time, easedProgress);
    float arcAlpha = 1.0 - sstep(arcThickness * 0.5, arcThickness, arc);
    float glow = 1.0 - sstep(arcThickness, arcThickness * 2.0, arc);

    float4 newColor = fragColor;
    if (arcAlpha > 0.0) {
        float4 arcColor = mix(ELECTRIC_COLOR, TRAIL_COLOR_ACCENT, 0.5 + 0.5 * sin(c.time * 20.0));
        newColor = mix(newColor, arcColor, arcAlpha * trailOpacity);
        float4 glowColor = ELECTRIC_COLOR * 0.5;
        if (c.overlay) glowColor.a = 1.0;
        newColor = mix(newColor, glowColor, glow * trailOpacity * GLOW_INTENSITY);
    }
    return mix(newColor, TRAIL_COLOR, cursorAlpha * CURSOR_OPACITY);
}

// MARK: - Silk (cursor_silk.glsl)

static float4 silk(float2 fragCoord, float4 fragColor, Ctx c) {
    const float DURATION = 0.24;
    const float MAX_TRAIL_LENGTH = 6.0;
    const float RIBBON_WIDTH = 0.30;
    const float CURVATURE = 0.20;
    const float BODY_OPACITY = 0.18;
    const float PEARL_OPACITY = 0.32;
    const float GLOW_OPACITY = 0.08;

    float age = c.time - c.change;
    if (age < 0.0 || age >= DURATION || min(c.cur.z, c.cur.w) <= 0.0 || min(c.prev.z, c.prev.w) <= 0.0) {
        return fragColor;
    }

    float2 halfSize = c.cur.zw * 0.5;
    float2 center = c.cur.xy + float2(halfSize.x, -halfSize.y);
    float2 previousCenter = c.prev.xy + c.prev.zw * float2(0.5, -0.5);
    float2 movement = c.prev.xy - c.cur.xy;
    if (dot(movement, movement) < 0.25) return fragColor;

    float2 delta = previousCenter - center;
    float distanceMoved = length(delta);
    if (distanceMoved < 0.5) return fragColor;

    float2 p = fragCoord - center;
    float2 cursorDistance = abs(p) - halfSize;
    if (max(cursorDistance.x, cursorDistance.y) <= 0.0) return fragColor;

    float unit = max(c.cur.z, c.cur.w);
    float2 along = delta / distanceMoved;
    float2 across = float2(-along.y, along.x);
    float x = dot(p, along);
    float yy = dot(p, across);
    float progress = age / DURATION;
    float remaining = 1.0 - progress;
    float contraction = remaining * remaining * remaining;
    float fade = 1.0 - sstep(0.0, 1.0, progress);
    float strength = mix(0.28, 1.0, sstep(0.0, 3.0, distanceMoved / unit));

    float2 edgeDistances = halfSize / max(abs(along), float2(0.0001));
    float attachment = min(edgeDistances.x, edgeDistances.y);
    float reach = max(min(distanceMoved, MAX_TRAIL_LENGTH * unit) - attachment, 0.0);
    if (reach <= 0.0) return fragColor;
    float ribbonLength = max(reach * contraction, 0.001);
    x -= attachment;

    float aa = 1.0;
    float glowRadius = max(1.0, unit * 0.12);
    float halfWidth = unit * RIBBON_WIDTH * 0.5 * strength;
    float bend = min(unit * CURVATURE, ribbonLength * 0.20) * strength;
    float margin = halfWidth + bend + glowRadius + aa;
    if (x < -margin || x > ribbonLength + margin || abs(yy) > margin) return fragColor;

    float t = clamp(x / ribbonLength, 0.0, 1.0);
    float arch = 4.0 * t * (1.0 - t);
    float centerline = bend * arch;
    float slope = 4.0 * bend * (1.0 - 2.0 * t) / ribbonLength;
    float perpendicular = (yy - centerline) / sqrt(1.0 + slope * slope);
    float width = halfWidth * (1.0 - t) * (0.65 + 0.35 * arch);
    float sideDistance = abs(perpendicular) - width;
    float endDistance = max(-x, x - ribbonLength);
    float2 outside = max(float2(endDistance, sideDistance), float2(0.0));
    float ribbonDistance = length(outside) + min(max(endDistance, sideDistance), 0.0);

    float envelope = fade * strength * sstep(0.0, 2.0 * aa, ribbonLength);
    float body = (1.0 - sstep(-aa, aa, ribbonDistance)) * BODY_OPACITY;
    float glow = (1.0 - sstep(0.0, glowRadius, max(ribbonDistance, 0.0))) * GLOW_OPACITY;

    float edgeDistance = abs(perpendicular - width * 0.65);
    float pearlWidth = max(0.5, unit * 0.025);
    float pearl = (1.0 - sstep(0.0, pearlWidth + aa, edgeDistance)) *
                  arch * (1.0 - sstep(0.0, aa, endDistance)) * PEARL_OPACITY;

    float3 color = clamp(c.cursorColor.rgb, 0.0, 1.0);
    float3 pearlColor = mix(color, float3(1.0), 0.22);
    float opacity = clamp(c.cursorColor.a, 0.0, 1.0) * envelope;
    float alpha = c.overlay ? 1.0 : fragColor.a;
    float4 tint = float4(color * alpha, alpha);
    fragColor = mix(fragColor, tint, glow * opacity);
    fragColor = mix(fragColor, tint, body * opacity);
    fragColor = mix(fragColor, float4(pearlColor * alpha, alpha), pearl * opacity);
    return fragColor;
}

// MARK: - Swept trails (cursor_blaze_tapered, _no_trail, frozen, smear_gradient, smear_rainbow)

// The ghostty-shader-playground family shares one swept-rectangle frame.
// Kinds: 0 tapered, 1 no trail, 2 frozen, 3 gradient, 4 rainbow.
static float4 swept(float2 fragCoord, float4 fragColor, Ctx c, int kind) {
    float DURATION = kind == 3 ? 0.25 : (kind == 4 ? 0.50 : 0.30);
    float age = c.time - c.change;
    if (age < 0.0 || age >= DURATION || min(c.cur.z, c.cur.w) <= 0.0 || min(c.prev.z, c.prev.w) <= 0.0) {
        return fragColor;
    }

    float2 delta = c.prev.xy - c.cur.xy;
    float travelSquared = dot(delta, delta);
    if (travelSquared < 0.25) return fragColor;

    float2 halfSize = 0.5 * c.cur.zw;
    float2 p = fragCoord - c.cur.xy - float2(halfSize.x, -halfSize.y);
    float2 outside = abs(p) - halfSize;
    if (max(outside.x, outside.y) <= 0.0) return fragColor;

    float unit = max(c.cur.z, c.cur.w);
    float remaining = 1.0 - age / DURATION;
    float3 color;
    float opacity;

    if (kind == 1) {
        float radius = max(2.0, 0.38 * unit) * remaining;
        if (max(outside.x, outside.y) >= radius) return fragColor;
        float glow = 1.0 - sstep(0.0, radius, length(max(outside, float2(0.0))));
        color = c.cursorColor.rgb * (0.6 + 0.4 * glow);
        opacity = glow * remaining;
    } else {
        float travel = sqrt(travelSquared);
        float2 axis = delta / travel;
        float reach = min(travel, 8.0 * unit) * remaining * remaining * remaining;
        float2 extent = axis * (0.5 * reach);
        float2 bounds = abs(p - extent) - abs(extent) - halfSize;
        float2 normal = float2(-axis.y, axis.x);

        if (kind == 0 || kind == 2) {
            float radius = max(2.0, 0.24 * unit);
            if (max(bounds.x, bounds.y) >= radius) return fragColor;
            float width = dot(halfSize, abs(normal));
            if (kind == 0) {
                float taper = 1.0 - clamp(dot(p, axis) / max(reach, 0.5), 0.0, 1.0);
                float edge = max(abs(dot(p, normal)) - width * taper, max(bounds.x, bounds.y));
                float glow = (1.0 - sstep(0.0, radius, edge)) * taper;
                glow = max(glow, 1.0 - sstep(0.0, radius, length(max(outside, float2(0.0)))));
                color = c.cursorColor.rgb * (0.6 + 0.4 * glow);
                opacity = glow * remaining;
            } else {
                float edge = max(abs(dot(p, normal)) - width, max(bounds.x, bounds.y));
                float glow = 1.0 - sstep(0.0, radius, edge);
                float core = 1.0 - sstep(-1.0, radius * 0.5, edge);
                color = mix(float3(0.0, 0.0, 1.0), float3(0.502, 0.98, 1.0), core);
                opacity = glow * remaining;
            }
        } else {
            if (max(bounds.x, bounds.y) >= 1.0) return fragColor;
            float side = dot(p, normal);
            float strip = abs(side) - dot(halfSize, abs(normal));
            float edge = max(strip, max(bounds.x, bounds.y));
            if (edge >= 1.0) return fragColor;
            float t = clamp(dot(p, axis) / max(reach, 0.5), 0.0, 1.0);
            opacity = (1.0 - sstep(-1.0, 1.0, edge)) * remaining;
            if (kind == 3) {
                float3 gold = float3(1.0, 0.843, 0.0);
                float3 green = float3(0.216, 1.0, 0.58);
                float3 blue = float3(0.0, 0.663, 1.0);
                float phase = fract(t + age / DURATION) * 3.0;
                color = phase < 1.0 ? mix(gold, green, phase)
                      : phase < 2.0 ? mix(green, blue, phase - 1.0)
                                    : mix(blue, gold, phase - 2.0);
            } else {
                float phase = 6.283185 * (t - age / DURATION);
                float wave = phase + sin(phase + 4.0 * side / unit);
                color = 0.5 + 0.5 * sin(wave + float3(0.0, 2.094395, 4.188790));
            }
        }
    }

    float alpha = c.overlay ? 1.0 : fragColor.a;
    fragColor = mix(fragColor, float4(color * alpha, alpha), opacity * c.cursorColor.a);
    return fragColor;
}

// MARK: - Entry point

static float4 drawTrail(float2 fragCoord, float4 base, float effect, Ctx c) {
    // Most pixels in a gallery tile or split host are untouched. Keep this
    // test outside the switch so the common path only needs the input pixel.
    int index = int(effect + 0.5);
    float2 a = rectCenter(c.cur);
    float2 b = rectCenter(c.prev);
    float size = max(max(c.cur.z, c.cur.w), max(c.prev.z, c.prev.w));
    float pad = size + 3.0;
    if (index == 4) {
        // Blaze has a radial accent beyond the trail.
        pad += distance(a, b);
        b = a;
    } else if (index == 10) {
        b += (b - a) * 1.5;
        pad += 0.025 * c.res.y;
    } else if (index == 11 || index == 12) {
        pad += 0.03 * c.res.y;
    } else if (index >= 5 && index <= 9) {
        // Swept rectangles use origin displacement even on a shape change.
        float2 move = c.prev.xy - c.cur.xy;
        b = index == 6 ? a : a + move * min(1.0, 8.0 * size / max(0.5, length(move)));
    } else if (index == 13) {
        pad += max(2.0, 0.5 * size);
    }
    if (any(abs(fragCoord - (a + b) * 0.5) > abs(b - a) * 0.5 + pad)) return base;

    float4 result;
    switch (index) {
        case 1: result = warp(fragCoord, base, c); break;
        case 2: result = sweep(fragCoord, base, c); break;
        case 3: result = tail(fragCoord, base, c); break;
        case 4: result = blaze(fragCoord, base, c); break;
        case 5: result = swept(fragCoord, base, c, 0); break;
        case 6: result = swept(fragCoord, base, c, 1); break;
        case 7: result = swept(fragCoord, base, c, 2); break;
        case 8: result = swept(fragCoord, base, c, 3); break;
        case 9: result = swept(fragCoord, base, c, 4); break;
        case 10: result = teslaCoil(fragCoord, base, c); break;
        case 11: result = neonGlow(fragCoord, base, c, false); break;
        case 12: result = neonGlow(fragCoord, base, c, true); break;
        case 13: result = silk(fragCoord, base, c); break;
        default: result = base; break;
    }
    return result;
}

/// `effect` follows `CursorEffect.shaderIndex`. `frame` is (height px, px per point,
/// iResolution.y, cursor radius px): a small stage passes a full terminal's height, so the
/// shaders' screen-relative glows keep their size against a cell. `clock` is
/// (iTime, iTimeCursorChange); cursor rects arrive in Ghostty's pixel convention.
[[ stitchable ]] half4 cursorTrail(float2 position, SwiftUI::Layer layer, float effect, float4 frame, float2 clock,
                                   float4 current, float4 previous,
                                   float4 cursorColor, float4 colorA, float4 colorB) {
    float4 base = float4(layer.sample(position));
    CursorTrailContext c = {float2(frame.z), clock.x, clock.y, current, previous, cursorColor, colorA, colorB, frame.w, false};
    float2 fragCoord = float2(position.x * frame.y, frame.x - position.y * frame.y);

    return half4(drawTrail(fragCoord, base, effect, c));
}

// A focus change spans independent terminal surfaces. Recover the trail's
// premultiplied color and coverage without sampling either surface. Each
// mix writes its coverage to alpha in the same pass as its RGB contribution.
[[ stitchable ]] half4 paneCursorTrail(float2 position, float effect, float4 frame, float2 clock,
                                       float4 current, float4 previous,
                                       float4 cursorColor, float4 colorA, float4 colorB) {
    CursorTrailContext c = {float2(frame.z), clock.x, clock.y, current, previous, cursorColor, colorA, colorB, frame.w, true};
    float2 point = float2(position.x * frame.y, frame.x - position.y * frame.y);
    float4 ink = saturate(drawTrail(point, float4(0.0), effect, c));
    return half4(float4(min(ink.rgb, ink.aaa), ink.a));
}
