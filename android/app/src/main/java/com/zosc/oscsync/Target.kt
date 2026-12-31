package com.zosc.oscsync

import com.zosc.oscsync.discovery.Service
import org.json.JSONException
import org.json.JSONObject

/** Something this phone can play to. */
data class Target(
    val kind: Kind,
    val name: String,
    val host: String,
    val port: Int,
    val model: String? = null,
    /** Tells devices with the same name apart. */
    val uid: String = name
) {
    enum class Kind {
        /** A computer that runs ZoscSync and plays on its own speakers and on a HomePod. */
        HOST,

        /** A speaker that takes AirPlay 2 directly. */
        SPEAKER
    }

    /** Stays the same when the address changes. */
    val id: String get() = "$kind/$uid"

    val isHomePod: Boolean get() = model?.startsWith("AudioAccessory") == true

    fun toJson(): String = JSONObject().put("kind", kind.name).put("name", name).put("host", host).put("port", port).put("model", model).put("uid", uid).toString()

    companion object {
        private const val HOST_TYPE = "_oscsync._tcp"
        private const val AIRPLAY_TYPE = "_airplay._tcp"
        private const val RAOP_TYPE = "_raop._tcp"

        val TYPES = listOf(HOST_TYPE, AIRPLAY_TYPE, RAOP_TYPE)

        fun fromJson(text: String): Target? = try {
            val j = JSONObject(text)
            val name = j.getString("name")
            Target(Kind.valueOf(j.getString("kind")), name, j.getString("host"), j.getInt("port"), if (j.has("model")) j.getString("model") else null, j.optString("uid", name))
        } catch (e: JSONException) {
            null
        } catch (e: IllegalArgumentException) {
            null
        }

        /**
         * Hosts first, then HomePods, then other speakers. A speaker that shows up under both AirPlay types is
         * listed once. [reachable] picks one address for a device that has several.
         */
        fun from(services: List<Service>, reachable: (List<String>) -> String): List<Target> {
            val hosts = services.filter { it.type == HOST_TYPE }
                .map { Target(Kind.HOST, it.name, reachable(it.addresses), it.port, uid = it.txt["id"] ?: it.name) }
            val speakers = services.filter { it.type != HOST_TYPE }
                .sortedBy { if (it.type == AIRPLAY_TYPE) 0 else 1 }
                .map { speaker(it, reachable(it.addresses)) }
                .distinctBy { it.uid }.distinctBy { it.host to it.port }
            return hosts.sortedBy { it.name } + speakers.sortedWith(compareBy({ if (it.isHomePod) 0 else 1 }, { it.name }))
        }

        private fun speaker(s: Service, host: String): Target {
            // The older type puts the hardware address in front of the name: "AABBCCDDEEFF@Living Room".
            val old = s.type == RAOP_TYPE && '@' in s.name
            val name = if (old) s.name.substringAfter('@') else s.name
            val hardware = if (old) s.name.substringBefore('@') else s.txt["deviceid"]
            return Target(Kind.SPEAKER, name, host, s.port, s.txt["model"] ?: s.txt["am"], hardware?.replace(":", "")?.uppercase() ?: name)
        }
    }
}
