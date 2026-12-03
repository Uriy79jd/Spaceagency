// Minimal orthographic triangle rasterizer (albedo + normal + depth, alpha cutout) used to bake
// leaf cards / far impostors and to draw previews. No GPU needed.
#include <math.h>
#include <stdint.h>

void raster(int64_t ntri, const float *scr, const float *uv, const float *nrm,
            const uint8_t *tex, int tw, int th, int W, int H,
            float *zbuf, float *albedo, float *normal, float cut)
{
    for (int64_t t = 0; t < ntri; t++) {
        const float *s = scr + t * 9, *c = uv + t * 6, *n = nrm + t * 9;
        double x0 = s[0], y0 = s[1], x1 = s[3], y1 = s[4], x2 = s[6], y2 = s[7];
        double area = (x1 - x0) * (y2 - y0) - (x2 - x0) * (y1 - y0);
        if (fabs(area) < 1e-10) continue;
        int ax = (int)floor(fmin(x0, fmin(x1, x2))), bx = (int)ceil(fmax(x0, fmax(x1, x2)));
        int ay = (int)floor(fmin(y0, fmin(y1, y2))), by = (int)ceil(fmax(y0, fmax(y1, y2)));
        if (ax < 0) ax = 0;
        if (ay < 0) ay = 0;
        if (bx > W) bx = W;
        if (by > H) by = H;
        for (int py = ay; py < by; py++) {
            for (int px = ax; px < bx; px++) {
                double cx = px + 0.5, cy = py + 0.5;
                double w0 = ((x1 - cx) * (y2 - cy) - (x2 - cx) * (y1 - cy)) / area;
                double w1 = ((x2 - cx) * (y0 - cy) - (x0 - cx) * (y2 - cy)) / area;
                double w2 = 1.0 - w0 - w1;
                if (w0 < 0 || w1 < 0 || w2 < 0) continue;
                int i = py * W + px;
                float z = (float)(w0 * s[2] + w1 * s[5] + w2 * s[8]);
                if (z >= zbuf[i]) continue;
                double u = w0 * c[0] + w1 * c[2] + w2 * c[4];
                double v = w0 * c[1] + w1 * c[3] + w2 * c[5];
                u -= floor(u);
                v -= floor(v);
                int tx = (int)(u * tw), ty = (int)(v * th);
                if (tx >= tw) tx = tw - 1;
                if (ty >= th) ty = th - 1;
                const uint8_t *p = tex + ((int64_t)ty * tw + tx) * 4;
                if (p[3] < cut * 255.0f) continue;
                zbuf[i] = z;
                for (int k = 0; k < 3; k++) {
                    albedo[i * 3 + k] = p[k] / 255.0f;
                    normal[i * 3 + k] = (float)(w0 * n[k] + w1 * n[3 + k] + w2 * n[6 + k]);
                }
            }
        }
    }
}
