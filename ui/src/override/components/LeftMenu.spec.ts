import {describe, expect, it, vi} from "vitest"
import {defineComponent, ref} from "vue"
import {i18nMount} from "../../../tests/unit/i18nMount"

vi.mock("override/components/useLeftMenu", () => ({
    useLeftMenu: () => ({
        menu: ref([{id: "workspace", title: "Workspace", child: [{id: "flows", title: "Flows"}]}]),
    }),
}))

vi.mock("../../composables/useAdminTabs", () => ({
    useAdminTabs: () => ({adminTabs: []}),
}))

const SideBarStub = defineComponent({
    props: ["menu"],
    template: "<div data-test=\"sidebar\"><span v-for=\"item in menu\" :key=\"item.id ?? item.title\">{{ item.title }}</span><slot name=\"footer\" /></div>",
})

import LeftMenu from "./LeftMenu.vue"

function mountLeftMenu() {
    return i18nMount(LeftMenu, {
        messages: {
            "return to original menu": "Return to original menu",
            "exit menu": "Exit",
        },
        global: {
            stubs: {
                SideBar: SideBarStub,
                AdminItem: {props: ["tabs"], template: "<div data-test=\"admin-item\" />"},
                ProductTourItem: {template: "<div data-test=\"product-tour\" />"},
                Environment: {template: "<div data-test=\"environment\" />"},
                Auth: {template: "<div data-test=\"auth\" />"},
            },
        },
    })
}

describe("LeftMenu", () => {
    it("should show only the return entry by default, then the original menu with an exit entry", async () => {
        const wrapper = mountLeftMenu()

        expect(wrapper.text()).toBe("Return to original menu")

        await wrapper.get("[data-test=\"crsc-menu-toggle\"]").trigger("click")

        expect(wrapper.text()).toContain("Workspace")
        expect(wrapper.text()).toContain("Exit")
        expect(wrapper.get("[data-test=\"crsc-menu-toggle\"]").text()).toBe("Exit")

        await wrapper.get("[data-test=\"crsc-menu-toggle\"]").trigger("click")

        expect(wrapper.text()).toBe("Return to original menu")
    })
})
