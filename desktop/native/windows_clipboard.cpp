#include <windows.h>
#include <objidl.h>
#include <gdiplus.h>
#include <memory>
#include <mutex>
#include <string>
#include <vector>
#include "bridge.h"
extern "C" void native_written();
extern "C" HWND native_clipboard_owner();
static constexpr size_t CLIPBOARD_BUSY=SIZE_MAX-1;
static UINT pngFormat(){return RegisterClipboardFormatW(L"PNG");}
// Retry OpenClipboard briefly because co-resident clipboard managers and remote desktop tools
// briefly lock the clipboard upon WM_CLIPBOARDUPDATE.
static bool openClipboardWithRetry(HWND owner){
 for(int attempt=0;attempt<20;++attempt){
  if(OpenClipboard(owner))return true;
  Sleep(20);
 }
 return false;
}
static void ensureGdiplus(){
 static std::once_flag once;
 static ULONG_PTR token=0;
 std::call_once(once,[]{
  Gdiplus::GdiplusStartupInput input;
  Gdiplus::GdiplusStartup(&token,&input,nullptr);
 });
}
extern "C" char *native_clipboard_text(){
 std::string output;
 if(!openClipboardWithRetry(native_clipboard_owner()))return nullptr;
 if(!IsClipboardFormatAvailable(CF_HDROP)){
  HANDLE data=GetClipboardData(CF_UNICODETEXT);
  if(data){
   auto *text=(const wchar_t*)GlobalLock(data);
   if(text){
    size_t max=GlobalSize(data)/sizeof(wchar_t);
    size_t len=wcsnlen(text,max);
    if(len<=100001){
     int n=WideCharToMultiByte(CP_UTF8,0,text,(int)len,nullptr,0,nullptr,nullptr);
     output.resize(n);
     WideCharToMultiByte(CP_UTF8,0,text,(int)len,output.data(),n,nullptr,nullptr);
    }
    GlobalUnlock(data);
   }
  }
 }
 CloseClipboard();
 return _strdup(output.c_str());
}
static std::vector<unsigned char> encodePng(Gdiplus::Bitmap &bitmap){
 if(bitmap.GetLastStatus()!=Gdiplus::Ok||(unsigned long long)bitmap.GetWidth()*bitmap.GetHeight()>16000000)return {};
 const CLSID png={0x557cf406,0x1a04,0x11d3,{0x9a,0x73,0x00,0x00,0xf8,0x1e,0xf3,0x2e}};
 IStream *stream=nullptr;if(FAILED(CreateStreamOnHGlobal(nullptr,TRUE,&stream)))return {};
 std::vector<unsigned char> out;
 if(bitmap.Save(stream,&png,nullptr)==Gdiplus::Ok){STATSTG st={};stream->Stat(&st,STATFLAG_NONAME);if(st.cbSize.QuadPart<=2*1024*1024){LARGE_INTEGER zero={};stream->Seek(zero,STREAM_SEEK_SET,nullptr);out.resize((size_t)st.cbSize.QuadPart);ULONG n=0;stream->Read(out.data(),(ULONG)out.size(),&n);if(n!=out.size())out.clear();}}
 stream->Release();return out;
}
static std::vector<unsigned char> decodeDib(HANDLE dibHandle){
 SIZE_T dibSize=GlobalSize(dibHandle);
 auto *bmi=(const BITMAPINFO*)GlobalLock(dibHandle);
 if(!bmi)return {};
 std::vector<unsigned char> out;
 if(dibSize>=sizeof(BITMAPINFOHEADER)){
  const BITMAPINFOHEADER &h=bmi->bmiHeader;
  unsigned long long w=(unsigned long long)(h.biWidth<0?-h.biWidth:h.biWidth);
  unsigned long long ht=(unsigned long long)(h.biHeight<0?-h.biHeight:h.biHeight);
  if(h.biSize>=sizeof(BITMAPINFOHEADER)&&w>0&&ht>0&&w*ht<=16000000){
   size_t palette=0;
   if(h.biBitCount<=8)palette=(h.biClrUsed?h.biClrUsed:(1u<<h.biBitCount))*sizeof(RGBQUAD);
   else if(h.biCompression==BI_BITFIELDS)palette=3*sizeof(DWORD);
   size_t offset=h.biSize+palette;
   if(offset<dibSize){
    ensureGdiplus();
    std::unique_ptr<Gdiplus::Bitmap> image(Gdiplus::Bitmap::FromBITMAPINFO(bmi,(void*)((const BYTE*)bmi+offset)));
    if(image)out=encodePng(*image);
   }
  }
 }
 GlobalUnlock(dibHandle);
 return out;
}
extern "C" unsigned char *native_clipboard_png(size_t *length){
 *length=0;
 std::vector<unsigned char> bytes;
 if(!openClipboardWithRetry(native_clipboard_owner())){*length=CLIPBOARD_BUSY;return nullptr;}
 // Read actual image formats even if CF_HDROP is also present (e.g. chat apps copying images),
 // while never reading file paths from CF_HDROP.
 HANDLE data=GetClipboardData(pngFormat());
 if(data){
  SIZE_T size=GlobalSize(data);
  if(size>0&&size<=2*1024*1024){
   void *memory=GlobalLock(data);
   if(memory){bytes.assign((unsigned char*)memory,(unsigned char*)memory+size);GlobalUnlock(data);}
  } else {
   *length=SIZE_MAX;
  }
 } else {
  bool hadImage=false;
  if(HBITMAP bitmap=(HBITMAP)GetClipboardData(CF_BITMAP)){
   hadImage=true;
   BITMAP info={};GetObjectW(bitmap,sizeof(info),&info);
   if((unsigned long long)info.bmWidth*info.bmHeight<=16000000){
    ensureGdiplus();
    Gdiplus::Bitmap image(bitmap,nullptr);
    bytes=encodePng(image);
   }
  }
  if(bytes.empty()){
   if(HANDLE dib=GetClipboardData(CF_DIB)){
    hadImage=true;
    bytes=decodeDib(dib);
   }
  }
  if(hadImage&&bytes.empty())*length=SIZE_MAX;
 }
 CloseClipboard();
 if(bytes.empty())return nullptr;
 *length=bytes.size();
 auto *output=(unsigned char*)malloc(*length);
 if(!output){*length=0;return nullptr;}
 memcpy(output,bytes.data(),*length);
 return output;
}
extern "C" int native_clipboard_write(const char *text,const unsigned char *image,size_t length){
 if(length>2*1024*1024)return 0;
 HGLOBAL dib=nullptr;std::vector<unsigned char> png;
 if(length){
  ensureGdiplus();
  HGLOBAL source=GlobalAlloc(GMEM_MOVEABLE,length);if(!source)return 0;void *p=GlobalLock(source);memcpy(p,image,length);GlobalUnlock(source);
  IStream *stream=nullptr;if(FAILED(CreateStreamOnHGlobal(source,TRUE,&stream))){GlobalFree(source);return 0;}
  {Gdiplus::Bitmap bitmap(stream);png=encodePng(bitmap);if(!png.empty()){
    UINT w=bitmap.GetWidth(),h=bitmap.GetHeight();size_t size=(size_t)w*h*4;dib=GlobalAlloc(GMEM_MOVEABLE,sizeof(BITMAPINFOHEADER)+size);
    if(dib){auto *header=(BITMAPINFOHEADER*)GlobalLock(dib);*header={sizeof(BITMAPINFOHEADER),(LONG)w,-(LONG)h,1,32,BI_RGB,(DWORD)size,0,0,0,0};
      Gdiplus::BitmapData bd={};Gdiplus::Rect rect(0,0,w,h);
      if(bitmap.LockBits(&rect,Gdiplus::ImageLockModeRead,PixelFormat32bppARGB,&bd)==Gdiplus::Ok){for(UINT y=0;y<h;++y)memcpy((BYTE*)(header+1)+(size_t)y*w*4,(BYTE*)bd.Scan0+(ptrdiff_t)y*bd.Stride,(size_t)w*4);bitmap.UnlockBits(&bd);GlobalUnlock(dib);}else{GlobalUnlock(dib);GlobalFree(dib);dib=nullptr;}
    }
  }}stream->Release();if(png.empty()||!dib){if(dib)GlobalFree(dib);return 0;}
 }
 int n=MultiByteToWideChar(CP_UTF8,0,text,-1,nullptr,0);HGLOBAL stringMemory=nullptr,imageMemory=nullptr;
 if(*text){stringMemory=GlobalAlloc(GMEM_MOVEABLE,n*sizeof(wchar_t));if(!stringMemory){if(dib)GlobalFree(dib);return 0;}void *p=GlobalLock(stringMemory);MultiByteToWideChar(CP_UTF8,0,text,-1,(wchar_t*)p,n);GlobalUnlock(stringMemory);}
 if(!png.empty()){imageMemory=GlobalAlloc(GMEM_MOVEABLE,png.size());if(!imageMemory){if(stringMemory)GlobalFree(stringMemory);if(dib)GlobalFree(dib);return 0;}void *p=GlobalLock(imageMemory);memcpy(p,png.data(),png.size());GlobalUnlock(imageMemory);}
 if(!openClipboardWithRetry(native_clipboard_owner())){if(stringMemory)GlobalFree(stringMemory);if(imageMemory)GlobalFree(imageMemory);if(dib)GlobalFree(dib);return 0;}
 EmptyClipboard();bool ok=true;if(stringMemory&&!SetClipboardData(CF_UNICODETEXT,stringMemory)){GlobalFree(stringMemory);ok=false;}if(imageMemory&&!SetClipboardData(pngFormat(),imageMemory)){GlobalFree(imageMemory);ok=false;}if(dib&&!SetClipboardData(CF_DIB,dib)){GlobalFree(dib);ok=false;}
 native_written();CloseClipboard();native_written();return ok;
}
