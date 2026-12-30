// Madar: installs (and keeps up to date) the IPTV addon that runs inside the app.
const React = require('react');
const { useCore } = require('stremio/core');

const useMadarAddon = () => {
    const core = useCore();
    React.useEffect(() => {
        if (!window.webkit?.messageHandlers?.madar) return;
        const transportUrl = `${window.location.origin}/manifest.json`;
        const sync = async () => {
            try {
                const manifest = await (await fetch(transportUrl, { cache: 'no-store' })).json();
                const ctx = await core.transport.getState('ctx');
                const installed = ctx.profile.addons.find((addon) => addon.transportUrl === transportUrl);
                if (installed && JSON.stringify(installed.manifest.catalogs) === JSON.stringify(manifest.catalogs)) return;
                core.transport.dispatch({
                    action: 'Ctx',
                    args: {
                        action: installed ? 'UpgradeAddon' : 'InstallAddon',
                        args: { transportUrl, manifest, flags: { official: false, protected: false } },
                    },
                });
            } catch (e) {
                console.error('Madar addon sync failed', e);
            }
        };
        sync();
        window.addEventListener('focus', sync);
        return () => window.removeEventListener('focus', sync);
    }, [core.transport]);
};

module.exports = useMadarAddon;
