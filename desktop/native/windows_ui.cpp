#include "windows_ui.h"
#include "bridge.h"
#include <commctrl.h>
#include <uxtheme.h>
#include <objidl.h>
#include <gdiplus.h>
#include "windows_style.h"
#include <algorithm>
#include <memory>
#ifndef EM_SETCUEBANNER
#define EM_SETCUEBANNER 0x1501
#endif
namespace ui {
HWND list,detail,empty,search;
HFONT font,titleFont,smallFont;
std::vector<std::wstring> rows;
static HWND parent,refresh,sync,login,copy,copySel,more,picture,loadMoreBtn,clearSearchBtn;
static HBRUSH white=nullptr;
static std::wstring displayedState=L"正在连接";
static std::wstring state=L"正在连接";
static std::wstring currentQuery;
static std::string selectedId;
static std::string displayedId;
static bool detailLoaded=false;
static bool hasMoreItems=false;
static bool loadingMoreItems=false;
static bool resettingSearch=false;
static int totalItems=0;
static std::vector<std::string> ids;
static std::unique_ptr<Gdiplus::Bitmap> bitmap;
static IStream* imageStream=nullptr;
static ULONG_PTR gdiToken;
std::wstring wide(const char* text){int n=MultiByteToWideChar(CP_UTF8,0,text,-1,nullptr,0);std::wstring out(n,L'\0');MultiByteToWideChar(CP_UTF8,0,text,-1,out.data(),n);out.pop_back();return out;}
static std::string utf8(const std::wstring& s){if(s.empty())return "";int n=WideCharToMultiByte(CP_UTF8,0,s.c_str(),(int)s.size(),nullptr,0,nullptr,nullptr);std::string out(n,'\0');WideCharToMultiByte(CP_UTF8,0,s.c_str(),(int)s.size(),out.data(),n,nullptr,nullptr);return out;}
static std::wstring trimWide(const std::wstring& s){
 size_t start=0,end=s.size();
 while(start<end&&(s[start]==L' '||s[start]==L'\t'||s[start]==L'\r'||s[start]==L'\n'))++start;
 while(end>start&&(s[end-1]==L' '||s[end-1]==L'\t'||s[end-1]==L'\r'||s[end-1]==L'\n'))--end;
 return s.substr(start,end-start);
}
static std::wstring readSearchText(){
 if(!search)return L"";
 int n=GetWindowTextLengthW(search);
 std::wstring text(n+1,L'\0');
 GetWindowTextW(search,text.data(),n+1);
 text.resize(n);
 return text;
}
static std::wstring normalizeLineEndings(const std::wstring& value){
 std::wstring out;out.reserve(value.size());
 for(size_t i=0;i<value.size();++i){
  wchar_t ch=value[i];
  if(ch==L'\r'){out+=L"\r\n";if(i+1<value.size()&&value[i+1]==L'\n')++i;}
  else if(ch==L'\n')out+=L"\r\n";
  else out.push_back(ch);
 }
 return out;
}
static void updateSelectionButton(){
 DWORD start=0,end=0;
 if(detail)SendMessageW(detail,EM_GETSEL,(WPARAM)&start,(LPARAM)&end);
 bool hasSel=detailLoaded&&start!=end;
 if(copySel){
  bool visible=(GetWindowLongPtrW(copySel,GWL_STYLE)&WS_VISIBLE)!=0;
  if(visible!=hasSel)ShowWindow(copySel,hasSel?SW_SHOW:SW_HIDE);
  EnableWindow(copySel,hasSel?TRUE:FALSE);
 }
}
static bool needsDetailRepaint(HWND w,UINT msg,WPARAM wp){
 switch(msg){
  case WM_LBUTTONDOWN:case WM_LBUTTONUP:case WM_LBUTTONDBLCLK:case WM_RBUTTONUP:case WM_CAPTURECHANGED:
  case WM_KEYDOWN:case WM_KEYUP:case WM_SETFOCUS:case WM_KILLFOCUS:
  case WM_VSCROLL:case WM_HSCROLL:case WM_MOUSEWHEEL:
  case EM_SETSEL:case EM_SCROLL:case EM_LINESCROLL:case EM_SCROLLCARET:case WM_SETTEXT:
   return true;
  case WM_MOUSEMOVE:
   return (wp&MK_LBUTTON)!=0||GetCapture()==w;
  case WM_TIMER:
   return GetCapture()==w;
  default:
   return false;
 }
}
// Standard GDI controls do not preserve alpha on an extended DWM frame.
// Composite them into an explicitly opaque buffer so text and selections never become glass.
static LRESULT CALLBACK OpaqueControl(HWND w,UINT msg,WPARAM wp,LPARAM lp){
 auto original=(WNDPROC)GetPropW(w,L"Clipboard.OriginalProc");
 if(msg==WM_PAINT){
  PAINTSTRUCT ps;HDC target=BeginPaint(w,&ps);RECT r;GetClientRect(w,&r);HDC dc=nullptr;
  HPAINTBUFFER buffer=BeginBufferedPaint(target,&r,BPBF_TOPDOWNDIB,nullptr,&dc);
  if(buffer){CallWindowProcW(original,w,WM_PRINT,(WPARAM)dc,PRF_CLIENT|PRF_ERASEBKGND);BufferedPaintSetAlpha(buffer,&r,255);EndBufferedPaint(buffer,TRUE);}
  else CallWindowProcW(original,w,WM_PRINTCLIENT,(WPARAM)target,PRF_CLIENT);
  EndPaint(w,&ps);return 0;
 }
 if(w==detail){
  if(msg==WM_KEYDOWN&&(GetKeyState(VK_CONTROL)&0x8000)&&!(GetKeyState(VK_MENU)&0x8000)){
   if(wp=='A'){SendMessageW(w,EM_SETSEL,0,-1);InvalidateRect(w,nullptr,FALSE);UpdateWindow(w);updateSelectionButton();return 0;}
   if(wp=='C'){copySelection();return 0;}
  }
  if(msg==WM_CHAR&&(wp==1||wp==3))return 0;
 }
 if(w==search){
  if(msg==WM_KEYDOWN&&wp==VK_RETURN){submitSearch();return 0;}
  if(msg==WM_CHAR&&wp=='\r')return 0;
  if(msg==WM_KEYDOWN&&(GetKeyState(VK_CONTROL)&0x8000)&&!(GetKeyState(VK_MENU)&0x8000)&&wp=='A'){
   SendMessageW(w,EM_SETSEL,0,-1);return 0;
  }
 }
 if(msg==WM_SIZE){wchar_t cls[32];GetClassNameW(w,cls,32);if(wcscmp(cls,L"Button")==0){RECT r;GetClientRect(w,&r);SetWindowRgn(w,CreateRoundRectRgn(0,0,r.right+1,r.bottom+1,20,20),TRUE);}}
 auto result=CallWindowProcW(original,w,msg,wp,lp);
 if(w==detail&&needsDetailRepaint(w,msg,wp)){InvalidateRect(w,nullptr,FALSE);UpdateWindow(w);updateSelectionButton();}
 if(msg==WM_NCDESTROY)RemovePropW(w,L"Clipboard.OriginalProc");return result;
}
static HWND control(const wchar_t* cls,const wchar_t* text,DWORD style,int id){
 HWND w=CreateWindowExW(0,cls,text,WS_CHILD|WS_VISIBLE|style,0,0,1,1,parent,(HMENU)(INT_PTR)id,GetModuleHandleW(nullptr),nullptr);
 SendMessageW(w,WM_SETFONT,(WPARAM)font,TRUE);SetWindowTheme(w,L"Explorer",nullptr);SetPropW(w,L"Clipboard.OriginalProc",(HANDLE)SetWindowLongPtrW(w,GWLP_WNDPROC,(LONG_PTR)OpaqueControl));return w;
}
static void resetImage(){bitmap.reset();if(imageStream){imageStream->Release();imageStream=nullptr;}}
static LRESULT CALLBACK PictureProc(HWND w,UINT msg,WPARAM wp,LPARAM lp){
 if(msg==WM_PAINT||msg==WM_PRINTCLIENT){PAINTSTRUCT ps;HDC dc=msg==WM_PRINTCLIENT?(HDC)wp:BeginPaint(w,&ps);RECT r;GetClientRect(w,&r);FillRect(dc,&r,white);
  if(bitmap){Gdiplus::Graphics g(dc);g.SetInterpolationMode(Gdiplus::InterpolationModeHighQualityBicubic);
   float scale=(std::min)((float)(r.right-24)/bitmap->GetWidth(),(float)(r.bottom-24)/bitmap->GetHeight());
   float width=bitmap->GetWidth()*scale,height=bitmap->GetHeight()*scale;
   g.DrawImage(bitmap.get(),(r.right-width)/2,(r.bottom-height)/2,width,height);}
  if(msg==WM_PAINT)EndPaint(w,&ps);return 0;}
 return DefWindowProcW(w,msg,wp,lp);
}
void create(HWND window){
 parent=window;BufferedPaintInit();style::apply(window);white=CreateSolidBrush(style::colors().surface);HDC dc=GetDC(window);int dpi=GetDeviceCaps(dc,LOGPIXELSY);ReleaseDC(window,dc);
 font=CreateFontW(-MulDiv(10,dpi,72),0,0,0,FW_NORMAL,FALSE,FALSE,FALSE,DEFAULT_CHARSET,0,0,CLEARTYPE_QUALITY,0,L"Segoe UI");
 smallFont=CreateFontW(-MulDiv(9,dpi,72),0,0,0,FW_NORMAL,FALSE,FALSE,FALSE,DEFAULT_CHARSET,0,0,CLEARTYPE_QUALITY,0,L"Segoe UI");
 titleFont=CreateFontW(-MulDiv(18,dpi,72),0,0,0,FW_SEMIBOLD,FALSE,FALSE,FALSE,DEFAULT_CHARSET,0,0,CLEARTYPE_QUALITY,0,L"Microsoft YaHei UI");
 refresh=control(L"BUTTON",L"刷新",BS_OWNERDRAW|WS_TABSTOP,Refresh);
 sync=control(L"BUTTON",L"同步当前剪贴板",BS_OWNERDRAW|WS_TABSTOP,Sync);
 login=control(L"BUTTON",L"账号",BS_OWNERDRAW|WS_TABSTOP,Login);
 more=control(L"BUTTON",L"更多",BS_OWNERDRAW|WS_TABSTOP,More);
 copySel=control(L"BUTTON",L"复制选中",BS_OWNERDRAW|WS_TABSTOP,CopySelection);ShowWindow(copySel,SW_HIDE);EnableWindow(copySel,FALSE);
 copy=control(L"BUTTON",L"复制内容",BS_OWNERDRAW|WS_TABSTOP,Copy);EnableWindow(copy,FALSE);
 search=control(L"EDIT",L"",WS_BORDER|ES_AUTOHSCROLL|WS_TABSTOP,Search);
 SendMessageW(search,EM_SETCUEBANNER,TRUE,(LPARAM)L"搜索历史内容…");
 clearSearchBtn=control(L"BUTTON",L"×",BS_OWNERDRAW|WS_TABSTOP,ClearSearch);ShowWindow(clearSearchBtn,SW_HIDE);
 loadMoreBtn=control(L"BUTTON",L"加载更多",BS_OWNERDRAW|WS_TABSTOP,LoadMore);ShowWindow(loadMoreBtn,SW_HIDE);
 list=control(L"LISTBOX",L"历史记录",WS_VSCROLL|WS_TABSTOP|LBS_NOTIFY|LBS_OWNERDRAWFIXED|LBS_HASSTRINGS|LBS_NOINTEGRALHEIGHT,History);SendMessageW(list,LB_SETITEMHEIGHT,0,84);
 detail=control(L"EDIT",L"选择左侧记录，查看完整内容。",WS_VSCROLL|WS_TABSTOP|ES_MULTILINE|ES_READONLY|ES_AUTOVSCROLL|ES_NOHIDESEL,107);SendMessageW(detail,EM_SETLIMITTEXT,0,0);
 empty=control(L"STATIC",L"暂无记录\n\n登录同一账号后，在任一设备复制内容。",SS_CENTER,108);
 Gdiplus::GdiplusStartupInput input;Gdiplus::GdiplusStartup(&gdiToken,&input,nullptr);
 WNDCLASSW cls={};cls.lpfnWndProc=PictureProc;cls.hInstance=GetModuleHandleW(nullptr);cls.lpszClassName=L"SharedClipboardPreview";RegisterClassW(&cls);
 picture=control(L"SharedClipboardPreview",L"图片预览",0,109);ShowWindow(picture,SW_HIDE);layout(window);
}
void layout(HWND window){
 RECT r;GetClientRect(window,&r);int width=r.right,height=r.bottom;int left=(std::max)(290,(std::min)(360,width*2/5));int right=left+44;
 int panelBottom=height-76;
 MoveWindow(sync,width-362,30,156,38,TRUE);MoveWindow(refresh,width-194,30,72,38,TRUE);MoveWindow(login,width-110,30,72,38,TRUE);
 MoveWindow(more,width-110,height-53,72,32,TRUE);MoveWindow(copySel,width-300,121,104,34,TRUE);MoveWindow(copy,width-184,121,132,34,TRUE);
 bool hasQuery=!readSearchText().empty();
 int searchW=hasQuery?(left-58):(left-24);
 MoveWindow(search,36,160,searchW,28,TRUE);
 MoveWindow(clearSearchBtn,36+left-54,160,30,28,TRUE);
 ShowWindow(clearSearchBtn,hasQuery?SW_SHOW:SW_HIDE);
 int listTop=196;
 int listH=(std::max)(80,panelBottom-listTop-(hasMoreItems?48:12));
 MoveWindow(list,36,listTop,left-24,listH,TRUE);
 MoveWindow(loadMoreBtn,36,panelBottom-40,left-24,30,TRUE);
 ShowWindow(loadMoreBtn,hasMoreItems?SW_SHOW:SW_HIDE);
 MoveWindow(empty,44,248,left-40,120,TRUE);
 int paneWidth=width-right-24,paneHeight=height-274;
 bool hasImage=bitmap!=nullptr;
 MoveWindow(detail,right+24,181,paneWidth-48,hasImage?(std::min)(90,paneHeight/3):paneHeight,TRUE);
 MoveWindow(picture,right+24,280,paneWidth-48,(std::max)(80,height-370),TRUE);
 ShowWindow(picture,hasImage?SW_SHOW:SW_HIDE);InvalidateRect(window,nullptr,TRUE);
}
void theme(HWND window){style::apply(window);DeleteObject(white);white=CreateSolidBrush(style::colors().surface);RedrawWindow(window,nullptr,nullptr,RDW_INVALIDATE|RDW_ALLCHILDREN);}
static void text(HDC dc,const wchar_t* value,RECT r,COLORREF color,HFONT f,UINT flags=DT_LEFT|DT_SINGLELINE|DT_VCENTER){
 SetTextColor(dc,color);SetBkMode(dc,TRANSPARENT);SelectObject(dc,f);DrawTextW(dc,value,-1,&r,flags);
}
void render(HWND window,HDC dc){
 RECT r;GetClientRect(window,&r);if(r.right<=0||r.bottom<=0)return;
 // An alpha-preserving DIB leaves the outer canvas translucent for the DWM backdrop.
 // GDI painting an opaque full-window background would hide the acrylic entirely.
 BITMAPINFO info={};info.bmiHeader.biSize=sizeof(BITMAPINFOHEADER);info.bmiHeader.biWidth=r.right;info.bmiHeader.biHeight=-r.bottom;info.bmiHeader.biPlanes=1;info.bmiHeader.biBitCount=32;info.bmiHeader.biCompression=BI_RGB;
 void* pixels=nullptr;HBITMAP buffer=CreateDIBSection(dc,&info,DIB_RGB_COLORS,&pixels,nullptr,0);if(!buffer)return;
 HDC memory=CreateCompatibleDC(dc);auto previous=SelectObject(memory,buffer);
 {
  Gdiplus::Bitmap image(r.right,r.bottom,r.right*4,PixelFormat32bppPARGB,(BYTE*)pixels);Gdiplus::Graphics g(&image);g.SetSmoothingMode(Gdiplus::SmoothingModeAntiAlias);
  auto c=style::colors();g.Clear(style::color(c.background,style::glass()?72:255));
  int left=(std::max)(290,(std::min)(360,(int)r.right*2/5));
  RECT panel={24,108,left+24,r.bottom-76},preview={left+44,108,r.right-24,r.bottom-76};
  auto card=[&](RECT box){RECT shadow=box;OffsetRect(&shadow,0,2);style::rounded(g,shadow,17,Gdiplus::Color(12,34,48,88),Gdiplus::Color(0,0,0,0));style::rounded(g,box,16,style::color(c.surface),style::color(c.border));};
  card(panel);card(preview);
  style::label(g,L"共享剪贴板",{28,18,360,56},titleFont,c.text);
  style::label(g,displayedState.c_str(),{30,61,r.right-390,86},smallFont,c.muted);
  style::label(g,currentQuery.empty()?L"最近记录":L"搜索结果",{42,120,left-96,154},font,c.text);
  auto count=totalItems>(int)rows.size()?(std::to_wstring(rows.size())+L" / "+std::to_wstring(totalItems)):std::to_wstring(rows.size());
  style::label(g,count.c_str(),{left-104,120,left+6,154},smallFont,c.muted,true);
  style::label(g,L"内容预览",{left+66,120,r.right-312,156},font,c.text);
  Gdiplus::Pen divider(style::color(c.border),1);g.DrawLine(&divider,left+68,166,r.right-48,166);
  style::label(g,L"可在右侧选中部分文字按 Ctrl+C 复制 · 双击左侧记录复制全部",{30,r.bottom-55,r.right-150,r.bottom-20},smallFont,c.muted);
 }
 BitBlt(dc,0,0,r.right,r.bottom,memory,0,0,SRCCOPY);SelectObject(memory,previous);DeleteDC(memory);DeleteObject(buffer);
}
void paint(HWND window){PAINTSTRUCT ps;HDC dc=BeginPaint(window,&ps);render(window,dc);EndPaint(window,&ps);}
void draw(const DRAWITEMSTRUCT* i){
 auto c=style::colors();Gdiplus::Graphics g(i->hDC);g.SetSmoothingMode(Gdiplus::SmoothingModeAntiAlias);
 if(i->CtlID==History){
  if(i->itemID==(UINT)-1)return;bool selected=(i->itemState&ODS_SELECTED)!=0;
  FillRect(i->hDC,&i->rcItem,white);RECT box=i->rcItem;InflateRect(&box,-2,-4);
  if(selected)style::rounded(g,box,12,style::color(c.selected),style::color(c.selected));
  if(i->itemID>=rows.size())return;auto value=rows[i->itemID];auto split=value.find(L"  ");auto device=split==std::wstring::npos?L"剪贴板":value.substr(0,split);auto content=split==std::wstring::npos?value:value.substr(split+2);
  RECT a=i->rcItem;a.left+=18;a.right-=16;a.top+=12;a.bottom=a.top+22;text(i->hDC,device.c_str(),a,selected?c.selectedText:c.muted,smallFont,DT_LEFT|DT_SINGLELINE|DT_END_ELLIPSIS);
  a.top+=28;a.bottom=i->rcItem.bottom-10;text(i->hDC,content.c_str(),a,selected?c.selectedText:c.text,font,DT_LEFT|DT_SINGLELINE|DT_END_ELLIPSIS);
  if(i->itemState&ODS_FOCUS){RECT focus=box;InflateRect(&focus,-4,-4);DrawFocusRect(i->hDC,&focus);}
 }else{
  bool primary=i->CtlID==Sync||i->CtlID==Copy,disabled=(i->itemState&ODS_DISABLED)!=0,pressed=(i->itemState&ODS_SELECTED)!=0;
  bool onSurface=i->CtlID==Copy||i->CtlID==CopySelection||i->CtlID==LoadMore||i->CtlID==ClearSearch;
  // Paint the button corners in the surrounding surface; the system backdrop remains in the canvas.
  HBRUSH bg=CreateSolidBrush(onSurface?c.surface:c.background);FillRect(i->hDC,&i->rcItem,bg);DeleteObject(bg);
  COLORREF fill=disabled?c.border:primary?c.accent:c.surface;
  RECT box=i->rcItem;if(pressed)OffsetRect(&box,0,1);
  style::rounded(g,box,10,style::color(fill),style::color(primary?fill:c.border));
  wchar_t label[80];GetWindowTextW(i->hwndItem,label,80);text(i->hDC,label,box,disabled?c.muted:primary?c.buttonText:c.text,font,DT_CENTER|DT_SINGLELINE|DT_VCENTER);
  if(i->itemState&ODS_FOCUS){RECT focus=box;InflateRect(&focus,-4,-4);DrawFocusRect(i->hDC,&focus);}
 }
}
void status(const std::wstring& value){state=value;displayedState=value;InvalidateRect(parent,nullptr,FALSE);}
void invalidateDetail(){displayedId.clear();detailLoaded=false;updateSelectionButton();}
void copySelection(){
 DWORD start=0,end=0;
 if(detail)SendMessageW(detail,EM_GETSEL,(WPARAM)&start,(LPARAM)&end);
 if(start!=end){
  SendMessageW(detail,WM_COPY,0,0);
  displayedState=L"已复制选中内容";
  InvalidateRect(parent,nullptr,FALSE);
 }
}
void updateSearchControls(){if(parent)layout(parent);}
bool isResettingSearch(){return resettingSearch;}
void loadHistory(){invalidateDetail();displayedState=L"正在读取历史记录…";InvalidateRect(parent,nullptr,FALSE);sc_event(5,"");}
void submitSearch(){
 currentQuery=trimWide(readSearchText());
 updateSearchControls();
 displayedState=currentQuery.empty()?L"正在读取历史记录…":L"正在搜索历史记录…";
 InvalidateRect(parent,nullptr,FALSE);
 auto encoded=utf8(currentQuery);
 sc_event(18,encoded.c_str());
}
void clearSearch(){
 resettingSearch=true;
 SetWindowTextW(search,L"");
 resettingSearch=false;
 submitSearch();
}
void loadMore(){
 if(!hasMoreItems||loadingMoreItems)return;
 loadingMoreItems=true;
 SetWindowTextW(loadMoreBtn,L"正在加载…");
 EnableWindow(loadMoreBtn,FALSE);
 displayedState=L"正在加载更多记录…";
 InvalidateRect(parent,nullptr,FALSE);
 sc_event(19,"");
}
void begin(){
 int index=(int)SendMessageW(list,LB_GETCURSEL,0,0);selectedId=index>=0&&index<(int)ids.size()?ids[index]:"";
 rows.clear();ids.clear();SendMessageW(list,LB_RESETCONTENT,0,0);if(!detailLoaded||displayedId.empty())EnableWindow(copy,FALSE);
}
void add(const std::string& id,const std::wstring& row){ids.push_back(id);rows.push_back(row);SendMessageW(list,LB_ADDSTRING,0,(LPARAM)row.c_str());}
void end(int total,bool hasMore){
 totalItems=(std::max)(total,(int)rows.size());
 hasMoreItems=hasMore;
 loadingMoreItems=false;
 SetWindowTextW(loadMoreBtn,L"加载更多");
 EnableWindow(loadMoreBtn,TRUE);
 SetWindowTextW(empty,currentQuery.empty()?L"暂无记录\n\n登录同一账号后，在任一设备复制内容。":L"未找到匹配的剪贴板记录。");
 ShowWindow(empty,rows.empty()?SW_SHOW:SW_HIDE);status(state);layout(parent);
 if(rows.empty()){invalidateDetail();EnableWindow(copy,FALSE);SetWindowTextW(detail,currentQuery.empty()?L"暂无记录。点击“账号”登录，或同步当前剪贴板。":L"未找到匹配的剪贴板记录。");resetImage();layout(parent);return;}
 auto found=std::find(ids.begin(),ids.end(),selectedId);int index=found==ids.end()?0:(int)(found-ids.begin());SendMessageW(list,LB_SETCURSEL,index,0);
 if(detailLoaded&&!displayedId.empty()&&ids[index]==displayedId){EnableWindow(copy,TRUE);updateSelectionButton();return;}
 select();
}
void clear(){
 resettingSearch=true;if(search)SetWindowTextW(search,L"");resettingSearch=false;
 currentQuery.clear();hasMoreItems=false;loadingMoreItems=false;totalItems=0;
 if(loadMoreBtn){SetWindowTextW(loadMoreBtn,L"加载更多");EnableWindow(loadMoreBtn,TRUE);}
 invalidateDetail();begin();rows.clear();SetWindowTextW(detail,L"选择左侧记录，查看完整内容。");resetImage();layout(parent);ShowWindow(empty,SW_SHOW);
}
void select(){int index=(int)SendMessageW(list,LB_GETCURSEL,0,0);if(index<0)return;invalidateDetail();EnableWindow(copy,FALSE);resetImage();SetWindowTextW(detail,L"正在读取内容…");layout(parent);sc_event(12,ids[index].c_str());}
std::string selection(){int i=(int)SendMessageW(list,LB_GETCURSEL,0,0);return i>=0&&i<(int)ids.size()?ids[i]:"";}
void showDetail(const std::string& id,const std::wstring& value,const std::vector<unsigned char>& bytes,bool success){
 if(id!=selection())return;
 resetImage();auto normalized=normalizeLineEndings(value);SetWindowTextW(detail,normalized.c_str());SendMessageW(detail,EM_SETSEL,0,0);SendMessageW(detail,EM_SCROLLCARET,0,0);
 if(!bytes.empty()){HGLOBAL mem=GlobalAlloc(GMEM_MOVEABLE,bytes.size());void* buffer=GlobalLock(mem);if(buffer){memcpy(buffer,bytes.data(),bytes.size());GlobalUnlock(mem);if(SUCCEEDED(CreateStreamOnHGlobal(mem,TRUE,&imageStream))){bitmap.reset(Gdiplus::Bitmap::FromStream(imageStream));if(bitmap->GetLastStatus()!=Gdiplus::Ok)resetImage();}else GlobalFree(mem);}else GlobalFree(mem);}
 displayedId=id;detailLoaded=success;EnableWindow(copy,success&&!selection().empty());updateSelectionButton();layout(parent);
}
HBRUSH color(HDC dc){SetTextColor(dc,style::colors().text);SetBkColor(dc,style::colors().surface);return white;}
void destroy(){resetImage();if(gdiToken)Gdiplus::GdiplusShutdown(gdiToken);DeleteObject(font);DeleteObject(titleFont);DeleteObject(smallFont);DeleteObject(white);BufferedPaintUnInit();}
}
