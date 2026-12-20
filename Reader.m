#import "Bridge.h"
#import <ImageCaptureCore/ImageCaptureCore.h>
#import <dlfcn.h>
@interface Reader () <ICDeviceBrowserDelegate,ICCameraDeviceDelegate>
@end
@implementation Reader {
    ICDeviceBrowser *browser;
    ICCameraDevice *cam;
    NSArray<ICCameraFile *> *files;
    NSArray<NSString *> *names;
    NSUInteger generation, sequence;
    long long count, goal;
    double start;
    BOOL running;
}
- (long long)lengthAt:(NSInteger)i { return i>=0 && i<files.count ? files[i].fileSize : 0; }
- (long long)plannedBytes { return goal; }
- (NSString *)inspect {
    void *lib=dlopen("/System/Library/Frameworks/IOKit.framework/IOKit",RTLD_LAZY);
    if(!lib) return @"系统未开放 IOKit";
    CFMutableDictionaryRef (*match)(const char *)=dlsym(lib,"IOServiceMatching");
    int (*enumerate)(unsigned,CFDictionaryRef,unsigned *)=dlsym(lib,"IOServiceGetMatchingServices");
    unsigned (*next)(unsigned)=dlsym(lib,"IOIteratorNext");
    unsigned (*first)(unsigned,CFDictionaryRef)=dlsym(lib,"IOServiceGetMatchingService");
    CFTypeRef (*readKey)(unsigned,CFStringRef,CFAllocatorRef,unsigned)=dlsym(lib,"IORegistryEntryCreateCFProperty");
    int (*releaseIO)(unsigned)=dlsym(lib,"IOObjectRelease");
    NSMutableArray *out=[NSMutableArray array];
    NSArray *keys=[@"Device Speed|USBSpeed|USB Speed|PortSpeed|Speed|LinkSpeed|CurrentSpeed|NegotiatedSpeed|IOUSBDeviceSpeed|kUSBDeviceSpeed|bcdUSB|idVendor|idProduct|bMaxPacketSize0|IOPowerManagementState|CableSpeed|CableCurrent|CableType|CableVoltage|CableIdentity|E-Marker|CableVDO|CableVDO1|CableVDO2|CableID|CableActive|CableLength|USB4Supported|ThunderboltSupported|PortType|DataRole|PowerRole|PowerSource|Voltage|Current|CurrentAvailable|CurrentRequired|PDContract|PDVoltage|PDCurrent|USBPD|ActiveCable|Connected|Orientation|PortNumber" componentsSeparatedByString:@"|"];
    if(match && first && readKey && releaseIO) {
        for(NSString *cls in @[@"IOUSBHostDevice",@"IOUSBHostPort",@"AppleUSBHostPort",@"AppleUSBDeviceController",@"IOAccessoryManager",@"IOAccessoryPort",@"AppleHPMDevice",@"AppleHPMPort",@"AppleTypeCPhy",@"IOThunderboltController"]){
            unsigned iter=0, fallback=0;
            if(enumerate && next){
                CFDictionaryRef dict=match(cls.UTF8String);
                if(dict) enumerate(0,dict,&iter);
            }
            for(int n=0;n<16;n++){
                unsigned node=iter ? next(iter) : 0;
                if(!node && n==0){
                    CFDictionaryRef dict=match(cls.UTF8String);
                    if(dict) node=fallback=first(0,dict);
                }
                if(!node) break;
                NSString *stem=[NSString stringWithFormat:@"%@[%d]",cls,n+1];
                [out addObject:stem];
                for(NSString *key in keys){
                    id val=CFBridgingRelease(readKey(node,(__bridge CFStringRef)key,NULL,0));
                    if([val isKindOfClass:NSNumber.class] ||
                       ([val isKindOfClass:NSData.class] && [val length]<=64) ||
                       ([val isKindOfClass:NSString.class] && [val length]<=80 && [val rangeOfCharacterFromSet:NSCharacterSet.newlineCharacterSet].location==NSNotFound))
                        [out addObject:[NSString stringWithFormat:@"%@  %@ = %@",stem,key,val]];
                }
                releaseIO(node);
                if(fallback) break;
            }
            if(iter) releaseIO(iter);
        }
    }
    dlclose(lib);
    return out.count ? [out componentsJoinedByString:@"\n"] : @"没有可见的服务或属性";
}
- (void)emit:(NSString *)msg {
    if(self.update) self.update(msg,names ?: @[],count,start ? NSProcessInfo.processInfo.systemUptime-start : 0,running);
}
- (void)finish:(NSString *)msg {
    generation++; running=NO;
    [self emit:msg]; start=0; count=0;
}
- (void)stop {
    [self finish:@"已停止，当前读取请求可能仍在收尾"];
    cam.delegate=nil; [cam requestCloseSession]; cam=nil;
    browser.delegate=nil; [browser stop]; browser=nil;
    files=nil; names=nil; [self emit:@"已断开"];
}
- (void)scan {
    [self stop];
    browser=[ICDeviceBrowser new]; browser.delegate=self;
    [self emit:@"等待外接相机权限…"];
    NSUInteger token=generation;
    [browser requestContentsAuthorizationWithCompletion:^(ICAuthorizationStatus status){
        dispatch_async(dispatch_get_main_queue(),^{
            if(token!=self->generation) return;
            [self emit:@"寻找设备，请解锁手机并允许访问"];
            [self->browser start];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,15LL*NSEC_PER_SEC),dispatch_get_main_queue(),^{
                if(token==self->generation && !self->files.count)
                    [self emit:@"尚无可读文件。检查权限和连接，或使用下方手动计时。"];
            });
        });
    }];
}
- (void)deviceBrowser:(ICDeviceBrowser *)b didAddDevice:(ICDevice *)d moreComing:(BOOL)more {
    if(b!=browser || cam || ![d isKindOfClass:ICCameraDevice.class]) return;
    cam=(ICCameraDevice *)d; cam.delegate=self; [self emit:@"正在打开设备…"]; [cam requestOpenSession];
}
- (void)deviceBrowser:(ICDeviceBrowser *)b didRemoveDevice:(ICDevice *)d moreGoing:(BOOL)more {
    if(d==cam) [self stop];
}
- (void)didRemoveDevice:(ICDevice *)d { if(d==cam) [self stop]; }
- (void)device:(ICDevice *)d didOpenSessionWithError:(NSError *)e {
    if(d==cam) [self emit:e ? e.localizedDescription : @"正在读取目录…"];
}
- (void)device:(ICDevice *)d didCloseSessionWithError:(NSError *)e {
    if(d==cam){ files=nil; names=nil; [self finish:@"会话已结束，请重新扫描"]; }
}
- (void)deviceDidBecomeReadyWithCompleteContentCatalog:(ICCameraDevice *)d {
    if(d!=cam || running) return;
    NSMutableArray *list=[NSMutableArray array], *labels=[NSMutableArray array];
    for(ICCameraFile *f in d.mediaFiles){
        if(![f isKindOfClass:ICCameraFile.class] || f.fileSize<10000000) continue;
        [list addObject:f];

    }
    [list sortUsingComparator:^NSComparisonResult(ICCameraFile *a, ICCameraFile *b){
        return [@(b.fileSize) compare:@(a.fileSize)];
    }];
    [labels removeAllObjects];
    for(ICCameraFile *f in list) [labels addObject:[NSString stringWithFormat:@"%@ · %.0f MB",f.name ?: @"媒体文件",f.fileSize/1e6]];
    files=list; names=labels;
    [self emit:list.count ? @"选择本地视频，建议至少 1 GB" : @"没有找到 10 MB 以上的文件"];
}
- (void)run:(NSInteger)i {
    if(running || i<0 || i>=files.count) return;
    if(self.offsetBytes<0 || self.offsetBytes>=files[i].fileSize || self.limitBytes<=0) { [self finish:@"区间无效"]; return; }
    running=YES; generation++; count=0; goal=MIN(files[i].fileSize-self.offsetBytes,self.limitBytes);
    start=NSProcessInfo.processInfo.systemUptime;
    [self emit:@"分段读取中"]; [self chunk:files[i]];
}
- (void)chunk:(ICCameraFile *)file {
    if(NSProcessInfo.processInfo.thermalState>=NSProcessInfoThermalStateSerious){
        [self finish:@"本机过热，已停止"]; return;
    }
    NSUInteger token=generation, seq=++sequence;
    long long length=MIN(goal-count,MAX(1048576LL,MIN(self.blockBytes,67108864LL)));
    [file requestReadDataAtOffset:(self.offsetBytes+count) length:length completion:^(NSData *data,NSError *e){
        long long size=data.length;
        dispatch_async(dispatch_get_main_queue(),^{
            if(token!=self->generation || seq!=self->sequence) return;
            if(e || size<=0 || size>length){ [self finish:e.localizedDescription ?: @"读取失败，请改用手动计时"]; return; }
            self->count+=size;
            if(self->count==self->goal){ [self finish:@"完成 · 媒体读取均速"]; return; }
            [self emit:@"分段读取中"]; [self chunk:file];
        });
    }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,20LL*NSEC_PER_SEC),dispatch_get_main_queue(),^{
        if(token==self->generation && seq==self->sequence) [self finish:@"读取超时，请重新连接"];
    });
}
- (void)cameraDevice:(ICCameraDevice *)c didAddItems:(NSArray *)a {}
- (void)cameraDevice:(ICCameraDevice *)c didRemoveItems:(NSArray *)a {}
- (void)cameraDevice:(ICCameraDevice *)c didRenameItems:(NSArray *)a {}
- (void)cameraDeviceDidChangeCapability:(ICCameraDevice *)c {}
- (void)cameraDevice:(ICCameraDevice *)c didReceiveThumbnail:(CGImageRef)t forItem:(ICCameraItem *)i error:(NSError *)e {}
- (void)cameraDevice:(ICCameraDevice *)c didReceiveMetadata:(NSDictionary *)m forItem:(ICCameraItem *)i error:(NSError *)e {}
- (void)cameraDevice:(ICCameraDevice *)c didReceivePTPEvent:(NSData *)e {}
- (void)cameraDeviceDidEnableAccessRestriction:(ICCameraDevice *)c { if(c==cam) [self finish:@"设备已锁定"]; }
- (void)cameraDeviceDidRemoveAccessRestriction:(ICCameraDevice *)c {}
- (void)cameraDevice:(ICCameraDevice *)c didCompleteDeleteFilesWithError:(NSError *)e {}
@end
