set working-directory := '..'
set positional-arguments := true

[doc('逐台部署 k3s 节点，agent 在前、控制面最后，每台健康后再继续；默认跳过 comin 节点')]
deploy *nodes:
    @{{ justfile_directory() }}/utils/script/just/k8s-deploy.sh "$@"
