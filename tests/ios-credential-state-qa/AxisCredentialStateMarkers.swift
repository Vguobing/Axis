// Unwired iOS diagnostic source: only metadata for three fixed selector
// leaves inside the independent app's own container. No file contents,
// creation, permission/protection changes, or recovery.
import Foundation
import Darwin
enum AxisCredentialStateMarkers {
    typealias State=AxisCredentialStateQA.Status
    private struct Metadata:Equatable{
        let dev:UInt64,ino:UInt64,size:Int64,mode:UInt16,links:UInt16,uid:UInt32
        let seconds:Int64,nanos:Int64
        init(_ s:stat){
            dev=UInt64(truncatingIfNeeded:s.st_dev);ino=UInt64(s.st_ino);size=Int64(s.st_size)
            mode=s.st_mode;links=s.st_nlink;uid=s.st_uid
            seconds=Int64(s.st_mtimespec.tv_sec);nanos=Int64(s.st_mtimespec.tv_nsec)
        }
    }
    private enum Entry:Equatable{case absent,present(Metadata),unknown
        var status:State{switch self{case .absent:return .absent;case .present:return .present;case .unknown:return .unknown}}
    }
    private struct Observation:Equatable{let path:[Metadata];let leaves:[Entry]}
    private static let leaves=[("selected.v1",1024),("selected.pending",1024),("enrollment.pending",768)]
    private static let unknown=Array(repeating:State.unknown,count:3)
    private static func dir(_ fd:Int32)->Metadata?{
        var s=stat()
        guard fstat(fd,&s)==0,s.st_uid==geteuid(),(s.st_mode&S_IFMT)==S_IFDIR else{return nil}
        return Metadata(s)
    }
    private static func probe(_ root:String,ready:()->Bool)->Observation?{
        guard ready() else{return nil}
        let fd=open(root,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
        guard fd>=0 else{return nil}
        defer{_ = close(fd)}
        guard ready(),let base=dir(fd) else{return nil}
        func walk(_ parent:Int32,_ path:[Metadata],_ remaining:ArraySlice<String>)->Observation?{
            guard ready(),let name=remaining.first else{return nil}
            let child=openat(parent,name,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
            if child<0 {
                guard errno==ENOENT,ready() else{return nil}
                // Positive missing path is recorded with the descriptors of
                // all parents; a later independent probe must match.
                return Observation(path:path,leaves:Array(repeating:.absent,count:3))
            }
            defer{_ = close(child)}
            guard ready(),let meta=dir(child) else{return nil}
            let result:Observation?
            if remaining.count>1{result=walk(child,path+[meta],remaining.dropFirst())}
            else{
                guard ready(),meta.mode&0o777==0o700,flock(child,LOCK_SH|LOCK_NB)==0 else{return nil}
                defer{_ = flock(child,LOCK_UN)}
                func scan()->[Entry]{
                    leaves.map{leaf,maxBytes in
                        guard ready() else{return .unknown}
                        var s=stat()
                        if fstatat(child,leaf,&s,AT_SYMLINK_NOFOLLOW) != 0{return errno==ENOENT ? .absent:.unknown}
                        guard (s.st_mode&S_IFMT)==S_IFREG,s.st_uid==geteuid(),s.st_mode&0o777==0o600,s.st_nlink==1,
                              s.st_size>0,s.st_size<=off_t(maxBytes) else{return .unknown}
                        return .present(Metadata(s))
                    }
                }
                let a=scan(),b=scan()
                result=ready() && a==b && dir(child)==meta ? Observation(path:path+[meta],leaves:a):nil
            }
            // The child must still be bound to the exact same parent name;
            // no symlink following and no detached/replaced directory verdict.
            var linked=stat()
            guard ready(),fstatat(parent,name,&linked,AT_SYMLINK_NOFOLLOW)==0,Metadata(linked)==meta else{return nil}
            return result
        }
        return walk(fd,[base],["Library","Application Support","Axis-Remote-Selection-v1"][...])
    }
    private static func observe(_ root:String,ready:()->Bool)->[State]{
        guard ready(),let first=probe(root,ready:ready),ready(),let second=probe(root,ready:ready),ready(),first==second else{return unknown}
        return first.leaves.map{$0.status}
    }
#if AXIS_CREDENTIAL_STATE_TEST
    static func syntheticDirectory(_ root:String,ready:()->Bool)->[State]{observe(root,ready:ready)}
#endif
#if os(iOS)
    // No caller path. Native runtime app-container path only. This method is
    // not currently linked to any app; a future explicit consent gate owns it.
    static func exactMarkers(expectedGroup:String,confirmed:Bool,ready:()->Bool)->[State]{
        guard confirmed,ready(),Bundle.main.bundleIdentifier==AxisCredentialReadinessQA.bundleID,
              Bundle.main.object(forInfoDictionaryKey:"AxisCredentialPersistenceQAGroup") as? String==expectedGroup,
              AxisCredentialReadinessQA.Snapshot(sceneForeground:true,appActive:true,protectedData:true,hardwareAvailable:true,bundleID:Bundle.main.bundleIdentifier,accessGroup:expectedGroup).group == .ready
        else{return unknown}
        return observe(NSHomeDirectory(),ready:ready)
    }
#endif
}
