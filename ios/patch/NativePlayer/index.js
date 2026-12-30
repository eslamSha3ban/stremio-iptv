// Madar: plays through the iPhone's native player, while keeping Stremio's own
// Player model so that progress, Continue Watching and next episode still work.
const React = require('react');
const { useParams, useNavigate } = require('react-router');
const { useGoBack, toPath } = require('stremio-router');
const usePlayer = require('../Player/usePlayer');
const { withCoreSuspender } = require('stremio/common');

const DEVICE = 'ios';
const post = (message) => window.webkit.messageHandlers.madar.postMessage(message);

const NativePlayer = () => {
    const { stream, streamTransportUrl, metaTransportUrl, type, id, videoId } = useParams();
    const urlParams = React.useMemo(() => ({
        stream, streamTransportUrl, metaTransportUrl, type, id, videoId
    }), [stream, streamTransportUrl, metaTransportUrl, type, id, videoId]);
    const navigate = useNavigate();
    const goBack = useGoBack();
    const [player, , , timeChanged, , pausedChanged, ended, nextVideo] = usePlayer(urlParams);
    const started = React.useRef(null);
    const handlers = React.useRef({});

    handlers.current = {
        time: (event) => timeChanged(event.time, event.duration, DEVICE),
        paused: (event) => pausedChanged(event.paused),
        close: () => goBack(),
        ended: () => {
            ended();
            const next = player.nextVideo;
            if (next === null || next === undefined) {
                goBack();
                return;
            }
            nextVideo();
            const link = next.deepLinks.player || next.deepLinks.metaDetailsStreams;
            navigate(toPath(link), { replace: true });
        },
    };

    React.useEffect(() => {
        window.madarPlayer = (event) => handlers.current[event.type] && handlers.current[event.type](event);
        return () => {
            delete window.madarPlayer;
            post({ type: 'stop' });
        };
    }, []);

    React.useEffect(() => {
        const content = player.selected && player.stream && player.stream.type === 'Ready' ? player.stream.content : null;
        if (content === null || typeof content.url !== 'string' || started.current === content.url) {
            return;
        }
        const request = player.selected.streamRequest;
        const item = player.libraryItem;
        const resume = item && request && request.path && item.state.video_id === request.path.id ? item.state.timeOffset : 0;
        started.current = content.url;
        post({
            type: 'play',
            url: content.url,
            title: player.title || '',
            resume: resume || 0,
            live: urlParams.type === 'tv' || urlParams.type === 'channel',
        });
    }, [player.selected, player.stream, player.libraryItem, player.title]);

    return <div style={{ width: '100%', height: '100%', background: '#000' }} />;
};

module.exports = withCoreSuspender(NativePlayer);
