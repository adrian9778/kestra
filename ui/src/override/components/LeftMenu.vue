<template>
    <SideBar
        v-if="menu"
        :menu="showOriginal ? menu : []"
        :showLink
        :collapsed
        @menu-collapse="onCollapse"
    >
        <template #footer>
            <div class="left-menu-footer">
                <template v-if="showOriginal">
                    <ProductTourItem v-if="!collapsed" />
                    <AdminItem :tabs="adminTabs" />
                    <Environment />
                    <Auth />
                </template>
                <KsSideBarItem
                    data-test="crsc-menu-toggle"
                    :title="showOriginal ? t('exit menu') : t('return to original menu')"
                    @click="showOriginal = !showOriginal"
                />
            </div>
        </template>
    </SideBar>
</template>

<script setup lang="ts">
    import {ref} from "vue"
    import {useI18n} from "vue-i18n"
    import {KsSideBarItem} from "@kestra-io/design-system"

    import SideBar from "../../components/layout/SideBar.vue"
    import AdminItem from "../../components/admin/AdminItem.vue"
    import ProductTourItem from "../../components/onboarding/tour/ProductTourItem.vue"
    import Auth from "override/components/auth/Auth.vue"
    import Environment from "../../components/layout/Environment.vue"

    import {useLeftMenu} from "override/components/useLeftMenu"
    import {useAdminTabs} from "../../composables/useAdminTabs"

    withDefaults(defineProps<{
        showLink?: boolean
        collapsed?: boolean
    }>(), {
        showLink: true,
        collapsed: false,
    })

    const emit = defineEmits<{
        (e: "menu-collapse", folded: boolean): void
    }>()

    const {t} = useI18n({useScope: "global"})
    const {menu} = useLeftMenu()
    const {adminTabs} = useAdminTabs()
    const showOriginal = ref(false)

    function onCollapse(folded: boolean) {
        emit("menu-collapse", folded)
    }
</script>

<style scoped>
    .left-menu-footer {
        display: flex;
        flex-direction: column;
        gap: var(--ks-spacing-2);
        padding: var(--ks-spacing-4);
    }
</style>
