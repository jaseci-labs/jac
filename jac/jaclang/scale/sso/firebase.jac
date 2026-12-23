obj FirebaseSSOProvider(SSOProvider) {
    has project_id: str,
        _app: any = None;

    def postinit;
    async def handle_id_token(id_token: str) -> SSOUserInfo;
}
