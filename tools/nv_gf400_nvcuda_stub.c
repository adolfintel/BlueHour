/*
 * Lab-only nvcuda.dll compatibility shim for NVIDIA Endless City.
 *
 * The demo imports nine CUDA driver entry points. This shim intentionally
 * reports that no CUDA device exists. It is used only to determine whether
 * Direct3D11 rendering can proceed without a real CUDA context.
 */

#include <stdint.h>
#include <windows.h>

typedef int CUresult;
typedef void *CUcontext;
typedef int CUdevice;

#define CUDA_SUCCESS               0
#define CUDA_ERROR_UNKNOWN         1
#define CUDA_ERROR_NO_DEVICE       100
#define CUDA_ERROR_INVALID_CONTEXT 201

static CUresult stub_no_device(void)
{
    return CUDA_ERROR_NO_DEVICE;
}

__declspec(dllexport) CUresult cuInit(unsigned int flags)
{
    (void)flags;
    return stub_no_device();
}

__declspec(dllexport) CUresult cuDeviceGetCount(int *count)
{
    if (count)
        *count = 0;
    return CUDA_SUCCESS;
}

__declspec(dllexport) CUresult cuDeviceGet(CUdevice *device, int ordinal)
{
    (void)ordinal;
    if (device)
        *device = -1;
    return stub_no_device();
}

__declspec(dllexport) CUresult cuCtxCreate_v2(CUcontext *ctx, unsigned int flags, CUdevice device)
{
    (void)flags;
    (void)device;
    if (ctx)
        *ctx = NULL;
    return stub_no_device();
}

__declspec(dllexport) CUresult cuCtxDestroy(CUcontext ctx)
{
    (void)ctx;
    return CUDA_ERROR_INVALID_CONTEXT;
}

__declspec(dllexport) CUresult cuCtxPushCurrent(CUcontext ctx)
{
    (void)ctx;
    return CUDA_ERROR_INVALID_CONTEXT;
}

__declspec(dllexport) CUresult cuCtxPopCurrent(CUcontext *ctx)
{
    if (ctx)
        *ctx = NULL;
    return CUDA_ERROR_INVALID_CONTEXT;
}

__declspec(dllexport) CUresult cuD3D11GetDevices(unsigned int *count, CUdevice *devices,
                                                 unsigned int max_count, void *d3d_device,
                                                 int device_list)
{
    (void)devices;
    (void)max_count;
    (void)d3d_device;
    (void)device_list;
    if (count)
        *count = 0;
    return stub_no_device();
}

__declspec(dllexport) CUresult cuD3D11CtxCreate(CUcontext *ctx, CUdevice *device,
                                                unsigned int flags, void *d3d_device)
{
    (void)flags;
    (void)d3d_device;
    if (ctx)
        *ctx = NULL;
    if (device)
        *device = -1;
    return stub_no_device();
}

__declspec(dllexport) CUresult cuD3D11CtxCreateOnDevice(CUcontext *ctx, unsigned int flags,
                                                        void *d3d_device, CUdevice device)
{
    (void)flags;
    (void)d3d_device;
    (void)device;
    if (ctx)
        *ctx = NULL;
    return stub_no_device();
}

BOOL WINAPI DllMain(HINSTANCE instance, DWORD reason, void *unused)
{
    (void)unused;
    if (reason == DLL_PROCESS_ATTACH)
        DisableThreadLibraryCalls(instance);
    return TRUE;
}
