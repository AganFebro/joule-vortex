// JouleGlassBlur.dll — Native 64-bit Rainmeter plugin for Windows 11 Liquid Glass blur.
// Uses the same Windows.UI.Composition HostBackdropBrush + anti-aliased RoundedRectangleGeometry
// technique as Joule's own BlurUnderlay.cs, positioned directly beneath the Rainmeter skin HWND.

#define UNICODE
#define _UNICODE
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <commctrl.h>
#include <dwmapi.h>
#include <unknwn.h>
#include <stdint.h>
#include <math.h>

// ---------------------------------------------------------------------------
// Rainmeter API (dynamically resolved from Rainmeter.dll at runtime)
// ---------------------------------------------------------------------------
enum RmGetType {
    RMG_MEASURENAME = 0,
    RMG_SKIN = 1,
    RMG_SETTINGSFILE = 2,
    RMG_SKINNAME = 3,
    RMG_SKINWINDOWHANDLE = 4,
};

typedef void*  (__stdcall *PFN_RmGet)(void* rm, int type);
typedef double (__stdcall *PFN_RmReadFormula)(void* rm, LPCWSTR option, double defValue);
typedef void   (__stdcall *PFN_RmLog)(void* rm, int level, LPCWSTR message);

static PFN_RmGet         pRmGet = nullptr;
static PFN_RmReadFormula pRmReadFormula = nullptr;
static PFN_RmLog         pRmLog = nullptr;

static void ResolveRainmeterApi() {
    if (pRmGet) return;
    HMODULE hRm = GetModuleHandleW(L"Rainmeter.dll");
    if (!hRm) return;
    pRmGet         = (PFN_RmGet)GetProcAddress(hRm, "RmGet");
    pRmReadFormula = (PFN_RmReadFormula)GetProcAddress(hRm, "RmReadFormula");
    pRmLog         = (PFN_RmLog)GetProcAddress(hRm, "RmLog");
}

// ---------------------------------------------------------------------------
// WinRT / CoreMessaging / Composition dynamic imports & SDK-verified COM ABI
// ---------------------------------------------------------------------------
struct HSTRING_HEADER {
    union {
        void* Reserved1;
        char  Reserved2[24];
    } Reserved;
};
typedef void* HSTRING;

struct DispatcherQueueOptions {
    DWORD dwSize;
    int   threadType;    // 2 = DQTYPE_THREAD_CURRENT
    int   apartmentType; // 2 = DQTAT_COM_STA
};

struct Vector2 {
    float X;
    float Y;
};

typedef HRESULT (WINAPI *PFN_RoInitialize)(int initType);
typedef HRESULT (WINAPI *PFN_WindowsCreateStringReference)(LPCWSTR src, UINT32 len, HSTRING_HEADER* hdr, HSTRING* out);
typedef HRESULT (WINAPI *PFN_RoActivateInstance)(HSTRING classId, IUnknown** instance);
typedef HRESULT (WINAPI *PFN_CreateDispatcherQueueController)(DispatcherQueueOptions options, IUnknown** controller);

// Verified against Windows SDK 10.0.26100.0 (windows.ui.composition.h & interop)
static const GUID IID_ICompositorDesktopInterop =
    { 0x29E691FA, 0x4567, 0x4DCA, { 0xB3, 0x19, 0xD0, 0xF2, 0x07, 0xEB, 0x68, 0x07 } };
static const GUID IID_ICompositor =
    { 0xB403CA50, 0x7F8C, 0x4E83, { 0x98, 0x5F, 0xCC, 0x45, 0x06, 0x00, 0x36, 0xD8 } };
static const GUID IID_ICompositor3 =
    { 0xC9DD8EF0, 0x6EB1, 0x4E3C, { 0xA6, 0x58, 0x67, 0x5D, 0x9C, 0x64, 0xD4, 0xAB } };
static const GUID IID_ICompositor5 =
    { 0x48EA31AD, 0x7FCD, 0x4076, { 0xA7, 0x9C, 0x90, 0xCC, 0x4B, 0x85, 0x2C, 0x9B } };
static const GUID IID_ICompositor6 =
    { 0x7A38B2BD, 0xCEC8, 0x4EEB, { 0x83, 0x0F, 0xD8, 0xD0, 0x7A, 0xED, 0xEB, 0xC3 } };
static const GUID IID_ICompositionTarget =
    { 0xA1BEA8BA, 0xD726, 0x4663, { 0x81, 0x29, 0x6B, 0x5E, 0x79, 0x27, 0xFF, 0xA6 } };
static const GUID IID_ISpriteVisual =
    { 0x08E05581, 0x1AD1, 0x4F97, { 0x97, 0x57, 0x40, 0x2D, 0x76, 0xE4, 0x23, 0x3B } };
static const GUID IID_IVisual =
    { 0x117E202D, 0xA859, 0x4C89, { 0x87, 0x3B, 0xC2, 0xAA, 0x56, 0x67, 0x88, 0xE3 } };
static const GUID IID_ICompositionBrush =
    { 0xAB0D7608, 0x30C0, 0x40E9, { 0xB5, 0x68, 0xB6, 0x0A, 0x6B, 0xD1, 0xFB, 0x46 } };
static const GUID IID_ICompositionGeometry =
    { 0xE985217C, 0x6A17, 0x4207, { 0xAB, 0xD8, 0x5F, 0xD3, 0xDD, 0x61, 0x2A, 0x9D } };
static const GUID IID_ICompositionRoundedRectangleGeometry =
    { 0x8770C822, 0x1D50, 0x4B8B, { 0xB0, 0x13, 0x7C, 0x9A, 0x0E, 0x46, 0x93, 0x5F } };
static const GUID IID_ICompositionClip =
    { 0x1CCD2A52, 0xCFC7, 0x4ACE, { 0x99, 0x83, 0x14, 0x6B, 0xB8, 0xEB, 0x6A, 0x3C } };

// Helper to invoke COM vtable methods cleanly by slot index
template <typename Fn>
static inline Fn VCall(void* obj, int slot) {
    void** vt = *(void***)obj;
    return reinterpret_cast<Fn>(vt[slot]);
}

static inline void SafeRelease(IUnknown*& p) {
    if (p) { p->Release(); p = nullptr; }
}

// Process-wide Composition state (lives on Rainmeter's UI thread)
static HINSTANCE g_hInst = nullptr;
static bool      g_classReg = false;
static IUnknown* g_queue = nullptr;
static IUnknown* g_compositor = nullptr;

static LRESULT CALLBACK HostWndProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    if (msg == WM_NCHITTEST) return HTTRANSPARENT;
    if (msg == WM_MOUSEACTIVATE) return MA_NOACTIVATE;
    return DefWindowProcW(hwnd, msg, wp, lp);
}

static bool EnsureCompositor() {
    if (g_compositor) return true;

    HMODULE hCombase = LoadLibraryW(L"combase.dll");
    HMODULE hCoreMsg = LoadLibraryW(L"CoreMessaging.dll");
    if (!hCombase || !hCoreMsg) return false;

    auto pRoInit  = (PFN_RoInitialize)GetProcAddress(hCombase, "RoInitialize");
    auto pWinStr  = (PFN_WindowsCreateStringReference)GetProcAddress(hCombase, "WindowsCreateStringReference");
    auto pRoAct   = (PFN_RoActivateInstance)GetProcAddress(hCombase, "RoActivateInstance");
    auto pCreateQ = (PFN_CreateDispatcherQueueController)GetProcAddress(hCoreMsg, "CreateDispatcherQueueController");
    if (!pRoInit || !pWinStr || !pRoAct || !pCreateQ) return false;

    pRoInit(0); // RO_INIT_SINGLETHREADED (ignore RPC_E_CHANGED_MODE / S_FALSE)

    if (!g_queue) {
        DispatcherQueueOptions opts = { sizeof(DispatcherQueueOptions), 2, 2 };
        pCreateQ(opts, &g_queue); // May fail if thread already has a DispatcherQueue — that's fine
    }

    const wchar_t* cls = L"Windows.UI.Composition.Compositor";
    HSTRING_HEADER hdr = {};
    HSTRING hstr = nullptr;
    if (FAILED(pWinStr(cls, (UINT32)wcslen(cls), &hdr, &hstr))) return false;

    IUnknown* comp = nullptr;
    if (FAILED(pRoAct(hstr, &comp)) || !comp) return false;
    g_compositor = comp;
    return true;
}

static bool EnsureHostClass() {
    if (g_classReg) return true;
    WNDCLASSEXW wc = {};
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = HostWndProc;
    wc.hInstance = g_hInst;
    wc.lpszClassName = L"JouleGlassBlurHost";
    if (RegisterClassExW(&wc) || GetLastError() == ERROR_CLASS_ALREADY_EXISTS) {
        g_classReg = true;
        return true;
    }
    return false;
}

// ---------------------------------------------------------------------------
// Per-measure state
// ---------------------------------------------------------------------------
struct BlurMeasure {
    HWND      skinHwnd = nullptr;
    HWND      hostHwnd = nullptr;
    IUnknown* targetRaw = nullptr;      // DesktopWindowTarget
    IUnknown* target = nullptr;         // ICompositionTarget
    IUnknown* spriteRaw = nullptr;      // ISpriteVisual
    IUnknown* visual = nullptr;         // IVisual
    IUnknown* brush = nullptr;          // ICompositionBrush (HostBackdropBrush)
    IUnknown* geom = nullptr;           // ICompositionRoundedRectangleGeometry
    IUnknown* clip = nullptr;           // ICompositionClip
    float     radius = 28.0f;
    float     inset = 1.0f;
    float     opacity = 1.0f;
    int       targetW = 0;
    int       targetH = 0;
    bool      subclassed = false;
    bool      alive = false;
};

static void SyncBlur(BlurMeasure* m) {
    if (!m || !m->alive || !m->skinHwnd || !m->hostHwnd) return;

    RECT r = {};
    if (!GetWindowRect(m->skinHwnd, &r)) return;
    int rectW = r.right - r.left;
    int rectH = r.bottom - r.top;

    // Derive exact physical-to-logical scale (handles Windows DPI 125%/150%/200% AND Rainmeter zoom).
    float scale = 1.0f;
    if (m->targetW > 0 && rectW > 0) {
        scale = (float)rectW / (float)m->targetW;
    } else {
        HMODULE hUser32 = GetModuleHandleW(L"user32.dll");
        typedef UINT (WINAPI *PFN_GetDpiForWindow)(HWND);
        auto pGetDpi = hUser32 ? (PFN_GetDpiForWindow)GetProcAddress(hUser32, "GetDpiForWindow") : nullptr;
        if (pGetDpi) {
            UINT dpi = pGetDpi(m->skinHwnd);
            if (dpi >= 96) scale = (float)dpi / 96.0f;
        }
    }

    int w = rectW;
    int h = rectH;
    if (m->targetH > 0) {
        int scaledH = (int)lroundf((float)m->targetH * scale);
        if (scaledH > 4 && scaledH < h) h = scaledH;
    }

    bool show = (w > 4 && h > 4 && m->opacity > 0.001f && IsWindowVisible(m->skinHwnd) && !IsIconic(m->skinHwnd));

    if (show) {
        float physInset = m->inset * scale;
        float physRadius = m->radius * scale;
        float gw = (float)w - 2.0f * physInset;
        float gh = (float)h - 2.0f * physInset;
        if (gw < 1.0f) gw = 1.0f;
        if (gh < 1.0f) gh = 1.0f;

        typedef HRESULT (__stdcall *PutVec2Fn)(void*, Vector2);
        typedef HRESULT (__stdcall *PutFloatFn)(void*, float);

        VCall<PutVec2Fn>(m->geom, 7)(m->geom, { physRadius, physRadius });     // put_CornerRadius
        VCall<PutVec2Fn>(m->geom, 9)(m->geom, { physInset, physInset });       // put_Offset
        VCall<PutVec2Fn>(m->geom, 11)(m->geom, { gw, gh });                    // put_Size
        VCall<PutVec2Fn>(m->visual, 36)(m->visual, { (float)w, (float)h });    // put_Size
        VCall<PutFloatFn>(m->visual, 23)(m->visual, m->opacity);               // put_Opacity
    }

    // Place blur underlay directly behind the Rainmeter skin window (respects On Desktop / Normal / Topmost)
    SetWindowPos(
        m->hostHwnd,
        m->skinHwnd,
        r.left, r.top, w, h,
        SWP_NOACTIVATE | SWP_NOOWNERZORDER | (show ? SWP_SHOWWINDOW : SWP_HIDEWINDOW));
}

static void DestroyBlur(BlurMeasure* m) {
    if (!m) return;
    m->alive = false;

    if (m->subclassed && m->skinHwnd && IsWindow(m->skinHwnd)) {
        // Subclass proc pointer is passed at removal time
        m->subclassed = false;
    }

    if (m->target) {
        typedef HRESULT (__stdcall *PutRootFn)(void*, void*);
        VCall<PutRootFn>(m->target, 7)(m->target, nullptr);
    }

    SafeRelease(m->clip);
    SafeRelease(m->geom);
    SafeRelease(m->brush);
    SafeRelease(m->visual);
    SafeRelease(m->spriteRaw);
    SafeRelease(m->target);
    SafeRelease(m->targetRaw);

    if (m->hostHwnd && IsWindow(m->hostHwnd)) {
        DestroyWindow(m->hostHwnd);
    }
    m->hostHwnd = nullptr;
}

static LRESULT CALLBACK SkinSubclassProc(
    HWND hwnd, UINT msg, WPARAM wp, LPARAM lp, UINT_PTR uId, DWORD_PTR dwRefData)
{
    auto* m = reinterpret_cast<BlurMeasure*>(dwRefData);
    if (msg == WM_NCDESTROY) {
        RemoveWindowSubclass(hwnd, SkinSubclassProc, uId);
        if (m) {
            m->subclassed = false;
            DestroyBlur(m);
        }
        return DefSubclassProc(hwnd, msg, wp, lp);
    }

    LRESULT res = DefSubclassProc(hwnd, msg, wp, lp);
    if (m && m->alive && (msg == WM_WINDOWPOSCHANGED || msg == WM_SIZE || msg == WM_MOVE || msg == WM_SHOWWINDOW)) {
        SyncBlur(m);
    }
    return res;
}

static bool AttachBlur(BlurMeasure* m) {
    if (!m || !m->skinHwnd || !IsWindow(m->skinHwnd)) return false;
    if (!EnsureHostClass() || !EnsureCompositor()) return false;

    // Create click-through, non-activating, no-redirection-bitmap underlay window
    DWORD exStyle = 0x00200000L /* WS_EX_NOREDIRECTIONBITMAP */
                  | WS_EX_NOACTIVATE
                  | WS_EX_TOOLWINDOW
                  | WS_EX_TRANSPARENT;

    m->hostHwnd = CreateWindowExW(
        exStyle, L"JouleGlassBlurHost", L"", WS_POPUP,
        0, 0, 1, 1, nullptr, nullptr, g_hInst, nullptr);
    if (!m->hostHwnd) return false;

    int on = 1;
    DwmSetWindowAttribute(m->hostHwnd, 17 /* DWMWA_USE_HOSTBACKDROPBRUSH */, &on, sizeof(on));

    IUnknown* interop = nullptr;
    IUnknown* comp1 = nullptr;
    IUnknown* comp3 = nullptr;
    IUnknown* comp5 = nullptr;
    IUnknown* comp6 = nullptr;
    IUnknown* backdropRaw = nullptr;
    IUnknown* geomBase = nullptr;
    IUnknown* clipRaw = nullptr;

    bool ok = false;
    do {
        if (FAILED(g_compositor->QueryInterface(IID_ICompositorDesktopInterop, (void**)&interop))) break;
        if (FAILED(g_compositor->QueryInterface(IID_ICompositor, (void**)&comp1))) break;
        if (FAILED(g_compositor->QueryInterface(IID_ICompositor3, (void**)&comp3))) break;
        if (FAILED(g_compositor->QueryInterface(IID_ICompositor5, (void**)&comp5))) break;
        if (FAILED(g_compositor->QueryInterface(IID_ICompositor6, (void**)&comp6))) break;

        // DesktopWindowTarget
        typedef HRESULT (__stdcall *CreateTargetFn)(void*, HWND, BOOL, IUnknown**);
        if (FAILED(VCall<CreateTargetFn>(interop, 3)(interop, m->hostHwnd, TRUE, &m->targetRaw)) || !m->targetRaw) break;
        if (FAILED(m->targetRaw->QueryInterface(IID_ICompositionTarget, (void**)&m->target))) break;

        // SpriteVisual + IVisual
        typedef HRESULT (__stdcall *CreateOutFn)(void*, IUnknown**);
        if (FAILED(VCall<CreateOutFn>(comp1, 22)(comp1, &m->spriteRaw)) || !m->spriteRaw) break;
        if (FAILED(m->spriteRaw->QueryInterface(IID_IVisual, (void**)&m->visual))) break;

        // HostBackdropBrush -> ICompositionBrush
        if (FAILED(VCall<CreateOutFn>(comp3, 6)(comp3, &backdropRaw)) || !backdropRaw) break;
        if (FAILED(backdropRaw->QueryInterface(IID_ICompositionBrush, (void**)&m->brush))) break;

        // RoundedRectangleGeometry -> ICompositionGeometry -> GeometricClip -> ICompositionClip
        if (FAILED(VCall<CreateOutFn>(comp5, 20)(comp5, &m->geom)) || !m->geom) break;
        if (FAILED(m->geom->QueryInterface(IID_ICompositionGeometry, (void**)&geomBase))) break;

        typedef HRESULT (__stdcall *CreateClipFn)(void*, IUnknown*, IUnknown**);
        if (FAILED(VCall<CreateClipFn>(comp6, 7)(comp6, geomBase, &clipRaw)) || !clipRaw) break;
        if (FAILED(clipRaw->QueryInterface(IID_ICompositionClip, (void**)&m->clip))) break;

        // Wire visual tree: sprite.Brush = hostBackdrop, sprite.Clip = roundedClip, target.Root = sprite
        typedef HRESULT (__stdcall *PutPtrFn)(void*, void*);
        if (FAILED(VCall<PutPtrFn>(m->spriteRaw, 7)(m->spriteRaw, m->brush))) break;  // ISpriteVisual::put_Brush
        if (FAILED(VCall<PutPtrFn>(m->visual, 15)(m->visual, m->clip))) break;        // IVisual::put_Clip
        if (FAILED(VCall<PutPtrFn>(m->target, 7)(m->target, m->visual))) break;       // ICompositionTarget::put_Root

        ok = true;
    } while (false);

    SafeRelease(clipRaw);
    SafeRelease(geomBase);
    SafeRelease(backdropRaw);
    SafeRelease(comp6);
    SafeRelease(comp5);
    SafeRelease(comp3);
    SafeRelease(comp1);
    SafeRelease(interop);

    if (!ok) {
        DestroyBlur(m);
        return false;
    }

    m->alive = true;
    if (SetWindowSubclass(m->skinHwnd, SkinSubclassProc, (UINT_PTR)m, (DWORD_PTR)m)) {
        m->subclassed = true;
    }
    SyncBlur(m);
    return true;
}

// ---------------------------------------------------------------------------
// Rainmeter Plugin Exports
// ---------------------------------------------------------------------------
extern "C" {

__declspec(dllexport) void Initialize(void** data, void* rm) {
    ResolveRainmeterApi();
    auto* m = new BlurMeasure();
    *data = m;
    if (pRmGet) {
        m->skinHwnd = (HWND)pRmGet(rm, RMG_SKINWINDOWHANDLE);
    }
    if (m->skinHwnd) {
        AttachBlur(m);
    }
}

__declspec(dllexport) void Reload(void* data, void* rm, double* maxValue) {
    auto* m = reinterpret_cast<BlurMeasure*>(data);
    if (!m) return;
    if (pRmReadFormula) {
        double r = pRmReadFormula(rm, L"Radius", 28.0);
        double ins = pRmReadFormula(rm, L"Inset", 1.0);
        double op = pRmReadFormula(rm, L"Opacity", 1.0);
        double tw = pRmReadFormula(rm, L"Width", 0.0);
        double th = pRmReadFormula(rm, L"Height", 0.0);
        m->radius  = (float)(r < 0.0 ? 0.0 : r);
        m->inset   = (float)(ins < 0.0 ? 0.0 : ins);
        m->opacity = (float)(op < 0.0 ? 0.0 : (op > 1.0 ? 1.0 : op));
        m->targetW = (tw > 0.0) ? (int)lround(tw) : 0;
        m->targetH = (th > 0.0) ? (int)lround(th) : 0;
    }
    if (!m->alive && m->skinHwnd) {
        AttachBlur(m);
    } else {
        SyncBlur(m);
    }
    if (maxValue) *maxValue = 1.0;
}

__declspec(dllexport) double Update(void* data) {
    auto* m = reinterpret_cast<BlurMeasure*>(data);
    if (!m) return 0.0;
    if (m->alive) SyncBlur(m);
    return m->alive ? 1.0 : 0.0;
}

__declspec(dllexport) void Finalize(void* data) {
    auto* m = reinterpret_cast<BlurMeasure*>(data);
    if (!m) return;
    if (m->subclassed && m->skinHwnd && IsWindow(m->skinHwnd)) {
        RemoveWindowSubclass(m->skinHwnd, SkinSubclassProc, (UINT_PTR)m);
        m->subclassed = false;
    }
    DestroyBlur(m);
    delete m;
}

// Self-test entrypoint (used only during build verification, not called by Rainmeter)
__declspec(dllexport) int SelfTestBlur() {
    HWND dummy = CreateWindowExW(WS_EX_TOOLWINDOW, L"STATIC", L"", WS_POPUP, 0, 0, 200, 200, nullptr, nullptr, g_hInst, nullptr);
    if (!dummy) return -1;
    auto* m = new BlurMeasure();
    m->skinHwnd = dummy;
    bool ok = AttachBlur(m);
    if (m->subclassed) {
        RemoveWindowSubclass(dummy, SkinSubclassProc, (UINT_PTR)m);
        m->subclassed = false;
    }
    DestroyBlur(m);
    delete m;
    DestroyWindow(dummy);
    return ok ? 0 : -2;
}

BOOL WINAPI DllMain(HINSTANCE hinst, DWORD reason, LPVOID) {
    if (reason == DLL_PROCESS_ATTACH) {
        g_hInst = hinst;
        DisableThreadLibraryCalls(hinst);
    }
    return TRUE;
}

} // extern "C"
