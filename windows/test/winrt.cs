// 只为在没有 Windows 的机器上编 Media.cs：照 Windows 媒体控件的样子写的空壳，不跑。真机上用系统自带的 winmd。
using System;
using System.Collections.Generic;
namespace Windows.Foundation {
    public enum AsyncStatus { Started, Completed, Canceled, Error }
    public interface IAsyncOperation<T> { AsyncStatus Status { get; } T GetResults(); }
}
namespace Windows.Media.Control {
    using Windows.Foundation;
    public enum GlobalSystemMediaTransportControlsSessionPlaybackStatus { Closed, Opened, Changing, Stopped, Playing, Paused }
    public abstract class GlobalSystemMediaTransportControlsSessionPlaybackInfo { public abstract GlobalSystemMediaTransportControlsSessionPlaybackStatus PlaybackStatus { get; } }
    public abstract class GlobalSystemMediaTransportControlsSessionMediaProperties { public abstract string Title { get; } public abstract string Artist { get; } }
    public abstract class GlobalSystemMediaTransportControlsSession {
        public abstract string SourceAppUserModelId { get; }
        public abstract GlobalSystemMediaTransportControlsSessionPlaybackInfo GetPlaybackInfo();
        public abstract IAsyncOperation<GlobalSystemMediaTransportControlsSessionMediaProperties> TryGetMediaPropertiesAsync();
        public abstract IAsyncOperation<bool> TryPlayAsync(); public abstract IAsyncOperation<bool> TryPauseAsync(); public abstract IAsyncOperation<bool> TryTogglePlayPauseAsync(); public abstract IAsyncOperation<bool> TrySkipNextAsync(); public abstract IAsyncOperation<bool> TrySkipPreviousAsync();
    }
    public abstract class GlobalSystemMediaTransportControlsSessionManager {
        public static IAsyncOperation<GlobalSystemMediaTransportControlsSessionManager> RequestAsync() { throw new NotSupportedException(); }
        public abstract IReadOnlyList<GlobalSystemMediaTransportControlsSession> GetSessions(); public abstract GlobalSystemMediaTransportControlsSession GetCurrentSession();
    }
}
