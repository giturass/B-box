package io.nekohasekai.sfa.backend.model

import io.nekohasekai.libbox.OutboundGroup
import io.nekohasekai.libbox.OutboundGroupItem
import io.nekohasekai.libbox.proxyDisplayType

data class Group(
    val tag: String,
    val type: String,
    val displayType: String,
    val selectable: Boolean,
    val selected: String,
    val isExpand: Boolean,
    val items: List<GroupItem>,
) {
    constructor(item: OutboundGroup) : this(item.tag, item.type, proxyDisplayType(item.type), item.selectable, item.selected, item.isExpand, item.items.map { GroupItem(it) })
}

data class GroupItem(
    val tag: String,
    val type: String,
    val displayType: String,
    val urlTestTime: Long,
    val urlTestDelay: Int,
) {
    constructor(item: OutboundGroupItem, displayType: String = proxyDisplayType(item.type)) : this(
        item.tag,
        item.type,
        displayType,
        item.urlTestTime,
        item.urlTestDelay,
    )
}

fun List<OutboundGroup>.mergeGroups(previous: List<Group>): List<Group> {
    val previousByTag = previous.associateBy { it.tag }
    val displayTypes = mutableMapOf<String, String>()
    fun displayType(type: String) = displayTypes.getOrPut(type) { proxyDisplayType(type) }

    return map { group ->
        val existing = previousByTag[group.tag]
        val items = group.items.mapIndexed { index, item ->
            val old = existing?.items?.getOrNull(index)
            if (old != null && old.tag == item.tag && old.type == item.type && old.urlTestTime == item.urlTestTime && old.urlTestDelay == item.urlTestDelay) {
                old
            } else {
                GroupItem(item, displayType(item.type))
            }
        }
        val updated = Group(
            group.tag,
            group.type,
            displayType(group.type),
            group.selectable,
            group.selected,
            group.isExpand,
            items,
        )
        if (existing == updated) existing else updated
    }
}
